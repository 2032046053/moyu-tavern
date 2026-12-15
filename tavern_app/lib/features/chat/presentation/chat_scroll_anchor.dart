import 'dart:async';
import 'package:flutter/material.dart';
import '../domain/chat_message.dart';

/// 桌面端与移动端共用的聊天室滚动锚定与精确消息定位协调器：
/// - P0-1：向上分页加载旧消息时锁定当前视口偏移，避免列表跳动；
/// - P0-2：搜索命中与书签跳转优先使用 `GlobalKey` + `Scrollable.ensureVisible`，
///         未挂载消息则按字符加权长度估算初跳后再做两次布局校正；
/// - P1-3：区分「贴底跟随」与「上滑阅读旧消息」两种阅读状态，避免强制打断阅读。
class ChatScrollAnchorCoordinator {
  ChatScrollAnchorCoordinator({
    required this.scrollController,
    this.bottomThreshold = 72.0,
    this.showJumpButtonThreshold = 120.0,
  });

  final ScrollController scrollController;
  final double bottomThreshold;
  final double showJumpButtonThreshold;

  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  int _jumpToken = 0;

  bool _isFollowingBottom = true;
  bool _showScrollToBottom = false;
  int _unreadWhileAway = 0;
  String? _lastKnownTailMessageId;
  int _lastKnownMessageCount = 0;

  bool get isFollowingBottom => _isFollowingBottom;
  bool get showScrollToBottom => _showScrollToBottom;
  int get unreadWhileAway => _unreadWhileAway;

  /// 为每条消息提供稳定的渲染 GlobalKey（用于精确 Scrollable.ensureVisible 定位）
  GlobalKey keyForMessage(String messageId) {
    return _itemKeys.putIfAbsent(
      messageId,
      () => GlobalKey(debugLabel: 'chat_msg_$messageId'),
    );
  }

  /// 清理已经不在当前消息列表中的陈旧 GlobalKey，避免长会话内存泄漏
  void pruneKeys(Iterable<String> activeMessageIds) {
    final active = activeMessageIds.toSet();
    if (_itemKeys.length <= active.length + 12) return;
    _itemKeys.removeWhere((key, _) => !active.contains(key));
  }

  /// 监听滚动偏移变化，返回 UI 状态（浮钮显示/未读计数）是否发生变化
  bool handleScrollUpdate() {
    if (!scrollController.hasClients) return false;
    final offset = scrollController.offset;
    final nextFollowing = offset <= bottomThreshold;
    final nextShowButton = offset > showJumpButtonThreshold;
    var changed = false;

    if (nextFollowing != _isFollowingBottom) {
      _isFollowingBottom = nextFollowing;
      changed = true;
    }
    if (nextFollowing && _unreadWhileAway != 0) {
      _unreadWhileAway = 0;
      changed = true;
    }
    if (nextShowButton != _showScrollToBottom) {
      _showScrollToBottom = nextShowButton;
      changed = true;
    }
    return changed;
  }

  /// 当消息列表发生变化时更新上滑阅读期间的未读新消息计数（仅在尾部新增时累计，顶部加载旧消息不计入）
  bool observeMessages(List<ChatMessage> messages) {
    pruneKeys(messages.map((m) => m.id));
    if (messages.isEmpty) {
      _lastKnownTailMessageId = null;
      _lastKnownMessageCount = 0;
      if (_unreadWhileAway != 0) {
        _unreadWhileAway = 0;
        return true;
      }
      return false;
    }

    final currentTailId = messages.last.id;
    final prevTailId = _lastKnownTailMessageId;
    final prevCount = _lastKnownMessageCount;
    _lastKnownTailMessageId = currentTailId;
    _lastKnownMessageCount = messages.length;

    if (prevTailId == null || prevTailId == currentTailId) {
      return false;
    }
    if (_isFollowingBottom) {
      if (_unreadWhileAway != 0) {
        _unreadWhileAway = 0;
        return true;
      }
      return false;
    }

    // 确认旧尾部仍在列表中，仅统计其之后新增的尾部消息条数
    final prevTailIdx = messages.lastIndexWhere((m) => m.id == prevTailId);
    final addedAtTail = prevTailIdx >= 0
        ? (messages.length - 1 - prevTailIdx)
        : (messages.length - prevCount).clamp(1, 5);
    if (addedAtTail > 0) {
      _unreadWhileAway += addedAtTail;
      return true;
    }
    return false;
  }

  /// 平滑滚回最新消息底部，并恢复贴底跟随态
  void scrollToBottom({bool animated = true}) {
    _jumpToken++;
    _isFollowingBottom = true;
    _unreadWhileAway = 0;
    if (!scrollController.hasClients) return;
    if (!animated) {
      scrollController.jumpTo(0);
      return;
    }
    scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// 用户发送消息后的智能滚底：
  /// - 仅在用户原本处于贴底状态，或明确传入 `force: true` 时自动滚底；
  /// - 若用户正在上翻查阅旧剧情，则不强行拉走阅读视口。
  void scrollOnSendIfFollowing({bool force = false}) {
    if (force || _isFollowingBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) => scrollToBottom());
    }
  }

  /// 在 reverse: true 的消息列表顶部加载更早历史时，锁定当前阅读偏移防跳动
  Future<void> preserveOffsetWhileLoadingOlder(
    Future<void> Function() loader,
  ) async {
    final beforeOffset =
        scrollController.hasClients ? scrollController.offset : null;
    await loader();
    if (beforeOffset == null || !scrollController.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scrollController.hasClients) return;
      final maxExtent = scrollController.position.maxScrollExtent;
      final clamped = beforeOffset.clamp(0.0, maxExtent);
      if ((scrollController.offset - clamped).abs() > 2.0) {
        scrollController.jumpTo(clamped);
      }
    });
  }

  /// 估算目标消息在 reverse: true 列表中的加权滚动偏移（按正文长度与状态栏/折叠块权重估算，
  /// 比纯索引线性比例更贴近长短混排气泡的真实高度）
  static double estimateWeightedTargetOffset({
    required List<ChatMessage> messages,
    required int targetIndex,
    required double maxScrollExtent,
  }) {
    if (messages.length <= 1 || maxScrollExtent <= 0) return 0.0;
    double weightOf(ChatMessage m) {
      final lenWeight = (m.content.length / 45.0).clamp(1.0, 18.0);
      final statusBonus = m.statusData != null ? 2.4 : 0.0;
      final loreBonus = m.worldbookHits.isNotEmpty ? 0.8 : 0.0;
      return 1.6 + lenWeight + statusBonus + loreBonus;
    }

    var totalWeight = 0.0;
    var newerWeight = 0.0;
    for (var i = 0; i < messages.length; i++) {
      final w = weightOf(messages[i]);
      totalWeight += w;
      if (i > targetIndex) {
        newerWeight += w;
      }
    }
    if (totalWeight <= 0) return 0.0;
    final ratio = (newerWeight / totalWeight).clamp(0.0, 1.0);
    return (maxScrollExtent * ratio).clamp(0.0, maxScrollExtent);
  }

  /// 精确滚动定位到指定消息 ID：
  /// 1. 若目标组件已挂载，直接调用 `Scrollable.ensureVisible` 精准对齐视野；
  /// 2. 若未挂载，先用加权高度估算初跳，随后在布局完成后做最多 2 轮二次校准。
  Future<void> jumpToMessage(
    String messageId,
    List<ChatMessage> messages,
  ) async {
    if (!scrollController.hasClients || messages.isEmpty) return;
    final idx = messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return;
    final token = ++_jumpToken;

    if (await _ensureVisibleIfMounted(messageId)) {
      return;
    }

    final maxScroll = scrollController.position.maxScrollExtent;
    final estimated = estimateWeightedTargetOffset(
      messages: messages,
      targetIndex: idx,
      maxScrollExtent: maxScroll,
    );
    scrollController.jumpTo(estimated);

    // 布局后二次校准：如果估算略偏导致尚未挂载，向目标方向微调并再做一次 ensureVisible
    for (var attempt = 0; attempt < 2; attempt++) {
      await _nextFrame();
      if (token != _jumpToken || !scrollController.hasClients) return;
      if (await _ensureVisibleIfMounted(messageId)) {
        return;
      }
      final updatedMax = scrollController.position.maxScrollExtent;
      final refined = estimateWeightedTargetOffset(
        messages: messages,
        targetIndex: idx,
        maxScrollExtent: updatedMax,
      );
      final delta = (refined - scrollController.offset).abs();
      if (delta > 24) {
        scrollController.jumpTo(refined);
      } else {
        // 小步探查邻域以促使 ListView.builder 挂载目标项
        final nudge = (attempt == 0 ? 180.0 : -360.0);
        final nextOffset =
            (scrollController.offset + nudge).clamp(0.0, updatedMax);
        scrollController.jumpTo(nextOffset);
      }
    }
    await _nextFrame();
    if (token != _jumpToken || !scrollController.hasClients) return;
    await _ensureVisibleIfMounted(messageId);
  }

  Future<bool> _ensureVisibleIfMounted(String messageId) async {
    final key = _itemKeys[messageId];
    final ctx = key?.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    await Scrollable.ensureVisible(
      ctx,
      alignment: 0.42,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
    return true;
  }

  Future<void> _nextFrame() {
    final completer = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  void resetForCharacterSwitch() {
    _jumpToken++;
    _itemKeys.clear();
    _isFollowingBottom = true;
    _showScrollToBottom = false;
    _unreadWhileAway = 0;
    _lastKnownTailMessageId = null;
    _lastKnownMessageCount = 0;
  }
}
