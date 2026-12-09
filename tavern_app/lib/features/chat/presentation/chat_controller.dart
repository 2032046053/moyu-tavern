import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../worldbook/domain/worldbook_package.dart';
import '../../worldbook/presentation/worldbook_controller.dart';
import '../data/mock_chat_repository.dart';
import '../domain/chat_message.dart';

String expandTavernMacros(
  String raw, {
  required String charName,
  required String userName,
}) {
  return raw
      .replaceAll(RegExp(r'\{\{char\}\}', caseSensitive: false), charName)
      .replaceAll(RegExp(r'\{\{user\}\}', caseSensitive: false), userName);
}

@immutable
class ChatSessionState {
  const ChatSessionState({
    required this.characterId,
    this.remoteChatId,
    this.activeTaskId,
    this.lastBilling = '',
    required this.messages,
    required this.lorebooks,
    this.boundWorldbooks = const [],
    this.enableEmbeddedLorebook = true,
    this.embeddedConstantCount = 0,
    this.embeddedSelectiveCount = 0,
    this.temperature = 0.85,
    this.presetId = 'preset_default',
    this.presetName = '墨屿通用 · 平衡沉浸',
    this.activeModelName = '默认模型',
    this.modelContextLimit = 131072,
    this.contextTokensUsed = 640,
    this.contextTokensLimit = 131072,
    this.autoContextLimit = true,
    this.isGenerating = false,
    this.hasMoreHistory = false,
    this.isLoadingMore = false,
    this.oldestSeq = 0,
    this.totalMessages = 0,
  });

  final String characterId;
  final String? remoteChatId;
  final String? activeTaskId;
  final String lastBilling;
  final List<ChatMessage> messages;
  final List<LorebookToggleItem> lorebooks;
  final List<BoundWorldbookItem> boundWorldbooks;
  final bool enableEmbeddedLorebook;
  final int embeddedConstantCount;
  final int embeddedSelectiveCount;
  final double temperature;
  final String presetId;
  final String presetName;
  final String activeModelName;
  final int modelContextLimit;
  final int contextTokensUsed;
  final int contextTokensLimit;
  final bool autoContextLimit;
  final bool isGenerating;
  final bool hasMoreHistory;
  final bool isLoadingMore;
  final int oldestSeq;
  final int totalMessages;

  /// 当前会话静态区（常驻前缀）总词条数
  int get totalStaticEntries =>
      (enableEmbeddedLorebook ? embeddedConstantCount : 0) +
      boundWorldbooks.fold<int>(0, (sum, b) => sum + b.effectiveStaticCount);

  /// 当前会话动态区（关键词按需触发）总词条数
  int get totalDynamicEntries =>
      (enableEmbeddedLorebook ? embeddedSelectiveCount : 0) +
      boundWorldbooks.fold<int>(0, (sum, b) => sum + b.effectiveDynamicCount);

  ChatSessionState copyWith({
    String? remoteChatId,
    String? activeTaskId,
    bool clearActiveTask = false,
    String? lastBilling,
    List<ChatMessage>? messages,
    List<LorebookToggleItem>? lorebooks,
    List<BoundWorldbookItem>? boundWorldbooks,
    bool? enableEmbeddedLorebook,
    int? embeddedConstantCount,
    int? embeddedSelectiveCount,
    double? temperature,
    String? presetId,
    String? presetName,
    String? activeModelName,
    int? modelContextLimit,
    int? contextTokensUsed,
    int? contextTokensLimit,
    bool? autoContextLimit,
    bool? isGenerating,
    bool? hasMoreHistory,
    bool? isLoadingMore,
    int? oldestSeq,
    int? totalMessages,
  }) {
    return ChatSessionState(
      characterId: characterId,
      remoteChatId: remoteChatId ?? this.remoteChatId,
      activeTaskId: clearActiveTask ? null : (activeTaskId ?? this.activeTaskId),
      lastBilling: lastBilling ?? this.lastBilling,
      messages: messages ?? this.messages,
      lorebooks: lorebooks ?? this.lorebooks,
      boundWorldbooks: boundWorldbooks ?? this.boundWorldbooks,
      enableEmbeddedLorebook:
          enableEmbeddedLorebook ?? this.enableEmbeddedLorebook,
      embeddedConstantCount:
          embeddedConstantCount ?? this.embeddedConstantCount,
      embeddedSelectiveCount:
          embeddedSelectiveCount ?? this.embeddedSelectiveCount,
      temperature: temperature ?? this.temperature,
      presetId: presetId ?? this.presetId,
      presetName: presetName ?? this.presetName,
      activeModelName: activeModelName ?? this.activeModelName,
      modelContextLimit: modelContextLimit ?? this.modelContextLimit,
      contextTokensUsed: contextTokensUsed ?? this.contextTokensUsed,
      contextTokensLimit: contextTokensLimit ?? this.contextTokensLimit,
      autoContextLimit: autoContextLimit ?? this.autoContextLimit,
      isGenerating: isGenerating ?? this.isGenerating,
      hasMoreHistory: hasMoreHistory ?? this.hasMoreHistory,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      oldestSeq: oldestSeq ?? this.oldestSeq,
      totalMessages: totalMessages ?? this.totalMessages,
    );
  }
}

class ChatSessionController extends StateNotifier<ChatSessionState> {
  ChatSessionController({
    required this.characterId,
    required this.characterName,
    required this.userName,
    required this.enableStatusBar,
    required this.chatRepository,
    required String openingMessage,
    required String initialLocation,
    required int initialAffinity,
    required List<WorldbookPackageModel> downloadedBooks,
  }) : super(
          ChatSessionState(
            characterId: characterId,
            messages: [
              ChatMessage(
                id: 'msg_opening',
                role: MessageRole.assistant,
                branches: [
                  expandTavernMacros(
                    openingMessage,
                    charName: characterName,
                    userName: userName,
                  ),
                ],
                statusData: enableStatusBar
                    ? CharacterStatusData(
                        timeText: '23:10 · 初遇',
                        location: initialLocation,
                        mood: '平静 · 略带好奇',
                        affinity: initialAffinity,
                        innerThought: '“今晚总算迎来了「$userName」这样有意思的访客。”',
                      )
                    : null,
                createdAt: DateTime.now(),
              ),
            ],
            lorebooks: [
              const LorebookToggleItem(
                id: 'lb_world',
                title: '酒馆主世界观与人设设定',
                keywords: '常驻激活',
                enabled: true,
              ),
              ...downloadedBooks.map(
                (b) => LorebookToggleItem(
                  id: b.id,
                  title: '【书库】${b.title}',
                  keywords: '含 ${b.effectiveEntriesCount} 词条 · 账号已入库',
                  enabled: true,
                ),
              ),
            ],
          ),
        ) {
    if (TavernApiClient.instance.hasToken) {
      Future.microtask(_loadRemoteSession);
    }
  }

  final String characterId;
  final String characterName;
  final String userName;
  final bool enableStatusBar;
  final ChatRepository chatRepository;

  StreamSubscription<dynamic>? _streamSub;
  Timer? _streamFlushTimer;
  String? _pendingStreamContent;
  String? _pendingStreamMessageId;
  int _pendingStreamBranchIndex = 0;
  DateTime _lastStreamFlushAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _variantCounter = 0;

  static const int _initialHistoryPageSize = 60;
  static const int _olderHistoryPageSize = 50;
  static const Duration _streamUiThrottle = Duration(milliseconds: 45);

  static CharacterStatusData? _parseStatus(dynamic raw) {
    if (raw is! Map<String, dynamic>) return null;
    return CharacterStatusData(
      timeText: (raw['timeText'] ?? '深夜').toString(),
      location: (raw['location'] ?? '酒馆内室').toString(),
      mood: (raw['mood'] ?? '平静').toString(),
      affinity: (raw['affinity'] as num?)?.toInt() ?? 65,
      innerThought: (raw['innerThought'] ?? '').toString(),
    );
  }

  static ChatMessage _parseServerMessage(Map<String, dynamic> m) {
    final rawBranches = m['branches'];
    final branches = rawBranches is List && rawBranches.isNotEmpty
        ? rawBranches.map((e) => e.toString()).toList()
        : <String>[''];
    return ChatMessage(
      id: (m['id'] ?? '').toString(),
      role: m['role'] == 'user' ? MessageRole.user : MessageRole.assistant,
      branches: branches,
      activeBranchIndex: (m['activeBranchIndex'] as num?)?.toInt() ?? 0,
      isStreaming: m['isStreaming'] == true,
      statusData: _parseStatus(m['statusData']),
      voiceDurationSec: (m['voiceDurationSec'] as num?)?.toInt(),
      createdAt: DateTime.tryParse((m['createdAt'] ?? '').toString()) ??
          DateTime.now(),
    );
  }

  static List<BoundWorldbookItem> _parseBoundWorldbooks(dynamic rawList) {
    if (rawList is! List) return const [];
    return rawList.whereType<Map<String, dynamic>>().map((item) {
      return BoundWorldbookItem(
        worldbookId: (item['worldbookId'] ?? '').toString(),
        title: (item['title'] ?? '未命名世界书').toString(),
        author: (item['author'] ?? '').toString(),
        enabled: item['enabled'] != false,
        scanDepth: (item['scanDepth'] as num?)?.toInt() ?? 8,
        tokenBudget: (item['tokenBudget'] as num?)?.toInt() ?? 2048,
        recursive: item['recursive'] != false,
        priority: (item['priority'] as num?)?.toInt() ?? 100,
        loadMode: WorldbookLoadMode.fromApi(item['loadMode']?.toString()),
        totalEntries: (item['totalEntries'] as num?)?.toInt() ?? 0,
        constantCount: (item['constantCount'] as num?)?.toInt() ?? 0,
        selectiveCount: (item['selectiveCount'] as num?)?.toInt() ?? 0,
        isPrivate: item['isPrivate'] == true,
      );
    }).toList();
  }

  Future<void> refreshRemoteSession() => _loadRemoteSession();

  Future<void> _loadRemoteSession() async {
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/chats/by-character/$characterId?limit=$_initialHistoryPageSize',
      );
      if (!mounted) return;
      final chatObj = res['chat'] as Map<String, dynamic>?;
      final rawMsgs = res['messages'];
      final rawLbs = res['lorebooks'];
      final rawBound = res['boundWorldbooks'];
      final rawEmb = res['embeddedLorebook'] as Map<String, dynamic>?;
      final hasMore = res['hasMore'] == true;
      final oldestSeq = (res['oldestSeq'] as num?)?.toInt() ?? 0;
      final totalMessages = (res['totalMessages'] as num?)?.toInt() ?? 0;

      final parsedMsgs = rawMsgs is List
          ? rawMsgs
              .whereType<Map<String, dynamic>>()
              .map(_parseServerMessage)
              .toList()
          : state.messages;

      final parsedLbs = rawLbs is List
          ? [
              const LorebookToggleItem(
                id: 'lb_world',
                title: '酒馆主世界观与人设设定',
                keywords: '常驻激活',
                enabled: true,
              ),
              ...rawLbs.whereType<Map<String, dynamic>>().map(
                    (l) => LorebookToggleItem(
                      id: (l['id'] ?? '').toString(),
                      title: (l['title'] ?? '').toString(),
                      keywords: (l['keywords'] ?? '').toString(),
                      enabled: l['enabled'] != false,
                    ),
                  ),
            ]
          : state.lorebooks;

      state = state.copyWith(
        remoteChatId: chatObj?['id']?.toString(),
        temperature:
            (chatObj?['temperature'] as num?)?.toDouble() ?? state.temperature,
        presetId: (chatObj?['presetId'] ?? state.presetId).toString(),
        presetName: (chatObj?['presetName'] ?? state.presetName).toString(),
        activeModelName:
            (chatObj?['activeModel'] ?? state.activeModelName).toString(),
        modelContextLimit:
            (chatObj?['modelContextLimit'] as num?)?.toInt() ??
                state.modelContextLimit,
        contextTokensLimit:
            (chatObj?['contextLimitTokens'] as num?)?.toInt() ??
                state.contextTokensLimit,
        autoContextLimit:
            chatObj?['autoContextLimit'] as bool? ?? state.autoContextLimit,
        contextTokensUsed:
            (chatObj?['contextTokensUsed'] as num?)?.toInt() ??
                state.contextTokensUsed,
        messages: parsedMsgs.isEmpty ? state.messages : parsedMsgs,
        lorebooks: parsedLbs,
        boundWorldbooks: rawBound is List
            ? _parseBoundWorldbooks(rawBound)
            : state.boundWorldbooks,
        enableEmbeddedLorebook: rawEmb?['enabled'] != false,
        embeddedConstantCount:
            (rawEmb?['constantCount'] as num?)?.toInt() ??
                state.embeddedConstantCount,
        embeddedSelectiveCount:
            (rawEmb?['selectiveCount'] as num?)?.toInt() ??
                state.embeddedSelectiveCount,
        hasMoreHistory: hasMore,
        isLoadingMore: false,
        oldestSeq: oldestSeq,
        totalMessages:
            totalMessages > 0 ? totalMessages : parsedMsgs.length,
      );
    } catch (_) {}
  }

  /// 向上分页拉取更早的历史对话记录，避免超长会话首次进入内存暴涨
  Future<void> loadOlderMessages() async {
    final chatId = state.remoteChatId;
    if (chatId == null ||
        !TavernApiClient.instance.hasToken ||
        !state.hasMoreHistory ||
        state.isLoadingMore ||
        state.oldestSeq <= 1) {
      return;
    }
    state = state.copyWith(isLoadingMore: true);
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/chats/$chatId/messages?beforeSeq=${state.oldestSeq}&limit=$_olderHistoryPageSize',
      );
      if (!mounted) return;
      final rawMsgs = res['messages'];
      final older = rawMsgs is List
          ? rawMsgs
              .whereType<Map<String, dynamic>>()
              .map(_parseServerMessage)
              .toList()
          : const <ChatMessage>[];
      final existingIds = state.messages.map((m) => m.id).toSet();
      final uniqueOlder =
          older.where((m) => !existingIds.contains(m.id)).toList();
      final nextOldestSeq =
          (res['oldestSeq'] as num?)?.toInt() ?? state.oldestSeq;
      state = state.copyWith(
        messages: [...uniqueOlder, ...state.messages],
        hasMoreHistory: res['hasMore'] == true && uniqueOlder.isNotEmpty,
        oldestSeq: nextOldestSeq > 0 ? nextOldestSeq : state.oldestSeq,
        isLoadingMore: false,
      );
    } catch (_) {
      if (mounted) {
        state = state.copyWith(isLoadingMore: false);
      }
    }
  }

  Future<void> sendUserMessage(String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty || state.isGenerating) return;

    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      await _sendRemoteMessage(content: text);
      return;
    }

    final userMsg = ChatMessage(
      id: 'user_${DateTime.now().microsecondsSinceEpoch}',
      role: MessageRole.user,
      branches: [text],
      createdAt: DateTime.now(),
    );
    _appendMockReplyAfter(userMsg, text);
  }

  Future<void> sendVoiceMessage({
    required int durationSec,
    String? filePath,
  }) async {
    if (state.isGenerating) return;
    final cleanSec = durationSec.clamp(1, 60);

    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      var transcript = '[语音消息 $cleanSec"]';
      if (filePath != null && filePath.isNotEmpty) {
        try {
          final asrText =
              await TavernApiClient.instance.uploadVoiceForAsr(filePath);
          if (asrText.isNotEmpty) {
            transcript = asrText;
          }
        } catch (_) {}
      }
      await _sendRemoteMessage(
        content: transcript,
        voiceDurationSec: cleanSec,
        localVoicePath: filePath,
      );
      return;
    }

    final voiceMsg = ChatMessage(
      id: 'voice_${DateTime.now().microsecondsSinceEpoch}',
      role: MessageRole.user,
      branches: ['[语音消息 $cleanSec"]'],
      voiceDurationSec: cleanSec,
      voiceFilePath: filePath,
      createdAt: DateTime.now(),
    );
    _appendMockReplyAfter(voiceMsg, 'voice_message_${cleanSec}s');
  }

  Future<void> _sendRemoteMessage({
    required String content,
    int? voiceDurationSec,
    String? localVoicePath,
  }) async {
    final chatId = state.remoteChatId!;
    state = state.copyWith(isGenerating: true);
    try {
      final res = await TavernApiClient.instance.postChatRequest(
        '/api/chats/$chatId/messages',
        {
          'content': content,
          if (voiceDurationSec != null) 'voiceDurationSec': voiceDurationSec,
        },
      );
      var userMsg =
          _parseServerMessage(res['userMessage'] as Map<String, dynamic>);
      if (localVoicePath != null) {
        userMsg = ChatMessage(
          id: userMsg.id,
          role: userMsg.role,
          branches: userMsg.branches,
          voiceDurationSec: voiceDurationSec,
          voiceFilePath: localVoicePath,
          createdAt: userMsg.createdAt,
        );
      }
      final aiMsg =
          _parseServerMessage(res['assistantMessage'] as Map<String, dynamic>);
      final taskId = (res['taskId'] ?? '').toString();

      state = state.copyWith(
        messages: [...state.messages, userMsg, aiMsg],
        activeTaskId: taskId,
        contextTokensUsed:
            (res['contextTokensUsed'] as num?)?.toInt() ??
                state.contextTokensUsed,
        contextTokensLimit:
            (res['contextLimitTokens'] as num?)?.toInt() ??
                state.contextTokensLimit,
        isGenerating: true,
      );

      _subscribeRemoteSse(
        taskId: taskId,
        messageId: aiMsg.id,
        branchIndex: 0,
      );
    } catch (_) {
      state = state.copyWith(isGenerating: false, clearActiveTask: true);
    }
  }

  void _cancelPendingStreamFlush() {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _pendingStreamContent = null;
    _pendingStreamMessageId = null;
  }

  void _applyPendingStreamFlush() {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    if (!mounted) return;
    final content = _pendingStreamContent;
    final msgId = _pendingStreamMessageId;
    final branchIdx = _pendingStreamBranchIndex;
    _pendingStreamContent = null;
    _pendingStreamMessageId = null;
    if (content == null || msgId == null) return;

    final idx = state.messages.indexWhere((m) => m.id == msgId);
    if (idx == -1) return;
    final msg = state.messages[idx];
    final branches = [...msg.branches];
    while (branches.length <= branchIdx) {
      branches.add('');
    }
    if (branches[branchIdx] == content && msg.isStreaming) return;
    branches[branchIdx] = content;
    final updated = [...state.messages]
      ..[idx] = msg.copyWith(branches: branches, isStreaming: true);
    _lastStreamFlushAt = DateTime.now();
    state = state.copyWith(messages: updated);
  }

  void _subscribeRemoteSse({
    required String taskId,
    required String messageId,
    required int branchIndex,
  }) {
    _streamSub?.cancel();
    _cancelPendingStreamFlush();
    _lastStreamFlushAt = DateTime.fromMillisecondsSinceEpoch(0);
    _streamSub = TavernApiClient.instance.subscribeTaskSse(taskId).listen(
      (frame) {
        if (!mounted) return;
        final idx = state.messages.indexWhere((m) => m.id == messageId);
        if (idx == -1) return;

        final msg = state.messages[idx];
        final branches = [...msg.branches];
        while (branches.length <= branchIndex) {
          branches.add('');
        }

        if (frame.event == 'chunk' || frame.event == 'snapshot') {
          final fullContent = (frame.data['content'] ?? '').toString();
          _pendingStreamContent = fullContent;
          _pendingStreamMessageId = messageId;
          _pendingStreamBranchIndex = branchIndex;

          final elapsed = DateTime.now().difference(_lastStreamFlushAt);
          if (elapsed >= _streamUiThrottle) {
            _applyPendingStreamFlush();
          } else if (_streamFlushTimer == null) {
            _streamFlushTimer = Timer(
              _streamUiThrottle - elapsed,
              _applyPendingStreamFlush,
            );
          }
        } else if (frame.event == 'done') {
          _cancelPendingStreamFlush();
          final finalContent =
              (frame.data['content'] ?? branches[branchIndex]).toString();
          branches[branchIndex] = finalContent;
          final statusObj = _parseStatus(frame.data['statusData']);
          final updated = [...state.messages]
            ..[idx] = msg.copyWith(
              branches: branches,
              isStreaming: false,
              statusData: statusObj ?? msg.statusData,
            );
          final bill = frame.data['billing'];
          var receipt = '';
          if (bill is Map) {
            final cost = (bill['cost'] as num?)?.toStringAsFixed(6);
            final balance = (bill['balanceAfter'] as num?)?.toStringAsFixed(4);
            receipt = '扣费 ¥$cost · 余额 ¥$balance\n'
                "输入 ${bill['promptTokens']} · 缓存命中 ${bill['cachedTokens']} · 输出 ${bill['completionTokens']} Token";
          }
          state = state.copyWith(
            lastBilling: receipt,
            messages: updated,
            isGenerating: false,
            clearActiveTask: true,
            contextTokensUsed: state.contextTokensUsed + 220,
          );
        } else if (frame.event == 'error') {
          _cancelPendingStreamFlush();
          final errText = (frame.data['message'] ?? '生成异常').toString();
          branches[branchIndex] =
              branches[branchIndex].isEmpty ? '*$errText*' : branches[branchIndex];
          final updated = [...state.messages]
            ..[idx] = msg.copyWith(branches: branches, isStreaming: false);
          state = state.copyWith(
            messages: updated,
            isGenerating: false,
            clearActiveTask: true,
          );
        }
      },
      onError: (_) {
        if (mounted) {
          stopGeneration();
        }
      },
    );
  }

  Future<void> regenerateLastAssistantMessage() async {
    if (state.isGenerating || state.messages.isEmpty) return;
    final last = state.messages.last;
    if (last.role != MessageRole.assistant) return;

    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      state = state.copyWith(isGenerating: true);
      try {
        final res = await TavernApiClient.instance.postChatRequest(
          '/api/chats/${state.remoteChatId}/regenerate',
          const {},
        );
        final updatedAi = _parseServerMessage(
          res['assistantMessage'] as Map<String, dynamic>,
        );
        final taskId = (res['taskId'] ?? '').toString();
        final list = [...state.messages]..[state.messages.length - 1] = updatedAi;
        state = state.copyWith(
          messages: list,
          activeTaskId: taskId,
          isGenerating: true,
        );
        _subscribeRemoteSse(
          taskId: taskId,
          messageId: updatedAi.id,
          branchIndex: updatedAi.activeBranchIndex,
        );
        return;
      } catch (_) {
        state = state.copyWith(isGenerating: false);
        return;
      }
    }

    final newBranches = [...last.branches, ''];
    final newIndex = newBranches.length - 1;
    final updatedLast = last.copyWith(
      branches: newBranches,
      activeBranchIndex: newIndex,
      isStreaming: true,
    );
    final updatedList = [...state.messages]
      ..[state.messages.length - 1] = updatedLast;
    state = state.copyWith(messages: updatedList, isGenerating: true);
    _startMockStreamingInto(
      messageId: last.id,
      branchIndex: newIndex,
      userPrompt: 'regenerate',
    );
  }

  void swipeBranch(String messageId, int delta) {
    if (state.isGenerating) return;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;

    final msg = state.messages[idx];
    if (msg.branchCount <= 1) return;

    final targetIndex =
        (msg.activeBranchIndex + delta).clamp(0, msg.branchCount - 1);
    if (targetIndex == msg.activeBranchIndex) return;

    final updated = msg.copyWith(activeBranchIndex: targetIndex);
    final updatedList = [...state.messages]..[idx] = updated;
    state = state.copyWith(messages: updatedList);

    if (TavernApiClient.instance.hasToken) {
      TavernApiClient.instance.patchJson(
        '/api/messages/$messageId',
        {'activeBranchIndex': targetIndex},
      ).catchError((_) => const <String, dynamic>{});
    }
  }

  void stopGeneration() {
    _streamSub?.cancel();
    _streamSub = null;
    _cancelPendingStreamFlush();

    final taskId = state.activeTaskId;
    if (taskId != null && TavernApiClient.instance.hasToken) {
      TavernApiClient.instance
          .postJson('/api/tasks/$taskId/abort', const {})
          .catchError((_) => const <String, dynamic>{});
    }

    final updatedList = state.messages.map((m) {
      if (m.isStreaming) {
        return m.copyWith(isStreaming: false);
      }
      return m;
    }).toList();

    state = state.copyWith(
      messages: updatedList,
      isGenerating: false,
      clearActiveTask: true,
    );
  }

  void editMessage(String messageId, String newContent) {
    final trimmed = newContent.trim();
    if (trimmed.isEmpty) return;

    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;

    final msg = state.messages[idx];
    final branches = [...msg.branches];
    branches[msg.activeBranchIndex] = trimmed;

    final updatedList = [...state.messages]
      ..[idx] = msg.copyWith(branches: branches);
    state = state.copyWith(messages: updatedList);

    if (TavernApiClient.instance.hasToken) {
      TavernApiClient.instance.patchJson(
        '/api/messages/$messageId',
        {'content': trimmed},
      ).catchError((_) => const <String, dynamic>{});
    }
  }

  void deleteMessage(String messageId) {
    if (state.isGenerating) return;
    final updatedList = state.messages.where((m) => m.id != messageId).toList();
    state = state.copyWith(messages: updatedList);

    if (TavernApiClient.instance.hasToken) {
      TavernApiClient.instance
          .deleteJson('/api/messages/$messageId')
          .catchError((_) => const <String, dynamic>{});
    }
  }

  void toggleLorebook(String lorebookId) {
    final updated = state.lorebooks
        .map((item) =>
            item.id == lorebookId ? item.copyWith(enabled: !item.enabled) : item)
        .toList();
    state = state.copyWith(lorebooks: updated);

    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      final disabled = updated.where((e) => !e.enabled).map((e) => e.id).toList();
      TavernApiClient.instance.patchJson(
        '/api/chats/${state.remoteChatId}/settings',
        {'disabledLorebookIds': disabled},
      ).catchError((_) => const <String, dynamic>{});
    }
  }

  /// 为当前角色绑定一本或多本世界书（支持叠加多本，保留已有绑定与加载区模式）
  Future<void> bindWorldbooks(
    List<WorldbookPackageModel> books, {
    WorldbookLoadMode defaultMode = WorldbookLoadMode.hybrid,
  }) async {
    final next = [...state.boundWorldbooks];
    final existingIds = next.map((b) => b.worldbookId).toSet();
    for (final book in books) {
      if (existingIds.contains(book.id)) continue;
      existingIds.add(book.id);
      next.add(
        BoundWorldbookItem(
          worldbookId: book.id,
          title: book.title,
          author: book.author,
          enabled: true,
          loadMode: defaultMode,
          totalEntries: book.effectiveEntriesCount,
          constantCount: book.constantCount,
          selectiveCount: book.selectiveCount,
          isPrivate: book.isPrivate,
        ),
      );
    }
    state = state.copyWith(boundWorldbooks: next);
    await _persistBoundWorldbooks(next);
  }

  /// 解绑指定世界书
  Future<void> unbindWorldbook(String worldbookId) async {
    final next = state.boundWorldbooks
        .where((b) => b.worldbookId != worldbookId)
        .toList();
    state = state.copyWith(boundWorldbooks: next);
    await _persistBoundWorldbooks(next);
  }

  /// 开关指定已绑定世界书
  Future<void> toggleBoundWorldbook(String worldbookId) async {
    final next = state.boundWorldbooks
        .map((b) => b.worldbookId == worldbookId
            ? b.copyWith(enabled: !b.enabled)
            : b)
        .toList();
    state = state.copyWith(boundWorldbooks: next);
    await _persistBoundWorldbooks(next);
  }

  /// 切换指定世界书的加载区策略（按词条规则 / 静态区常驻 / 动态按需触发）
  Future<void> configureWorldbook(BoundWorldbookItem item) async {
    final next = state.boundWorldbooks.map((b) => b.worldbookId == item.worldbookId ? item : b).toList();
    state = state.copyWith(boundWorldbooks: next);
    await _persistBoundWorldbooks(next);
  }

  Future<void> setBoundWorldbookMode(
    String worldbookId,
    WorldbookLoadMode mode,
  ) async {
    final next = state.boundWorldbooks
        .map((b) =>
            b.worldbookId == worldbookId ? b.copyWith(loadMode: mode) : b)
        .toList();
    state = state.copyWith(boundWorldbooks: next);
    await _persistBoundWorldbooks(next);
  }

  /// 开关角色卡自带内嵌世界书
  Future<void> toggleEmbeddedLorebook() async {
    final nextVal = !state.enableEmbeddedLorebook;
    state = state.copyWith(enableEmbeddedLorebook: nextVal);
    await _persistBoundWorldbooks(
      state.boundWorldbooks,
      enableEmbedded: nextVal,
    );
  }

  Future<void> _persistBoundWorldbooks(
    List<BoundWorldbookItem> bindings, {
    bool? enableEmbedded,
  }) async {
    if (!TavernApiClient.instance.hasToken || state.remoteChatId == null) {
      return;
    }
    try {
      final res = await TavernApiClient.instance.putJson(
        '/api/chats/${state.remoteChatId}/worldbooks',
        {
          'bindings': bindings
              .map(
                (b) => {
                  'worldbookId': b.worldbookId,
                  'enabled': b.enabled,
                  'priority': b.priority, 'scanDepth': b.scanDepth, 'tokenBudget': b.tokenBudget, 'recursive': b.recursive,
                  'loadMode': b.loadMode.apiValue,
                },
              )
              .toList(),
          if (enableEmbedded != null) 'enableEmbeddedLorebook': enableEmbedded,
        },
      );
      if (!mounted) return;
      if (res['boundWorldbooks'] is List) {
        state = state.copyWith(
          boundWorldbooks: _parseBoundWorldbooks(res['boundWorldbooks']),
        );
      }
    } catch (_) {}
  }

  /// 切换当前会话绑定的提示词预设（Prompt Pipeline + 采样参数包）
  Future<void> updatePreset(String presetId, {String? presetName}) async {
    state = state.copyWith(
      presetId: presetId,
      presetName: presetName ?? state.presetName,
    );
    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      try {
        final res = await TavernApiClient.instance.patchJson(
          '/api/chats/${state.remoteChatId}/settings',
          {'presetId': presetId},
        );
        if (!mounted) return;
        state = state.copyWith(
          presetId: (res['presetId'] ?? presetId).toString(),
          presetName:
              (res['presetName'] ?? presetName ?? state.presetName).toString(),
          temperature:
              (res['temperature'] as num?)?.toDouble() ?? state.temperature,
        );
      } catch (_) {}
    }
  }

  void setTemperature(double value) {
    final clamped = value.clamp(0.1, 1.5);
    state = state.copyWith(temperature: clamped);
    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      TavernApiClient.instance.patchJson(
        '/api/chats/${state.remoteChatId}/settings',
        {'temperature': clamped},
      ).catchError((_) => const <String, dynamic>{});
    }
  }

  /// 设置会话上下文预算（0 表示自动跟随当前模型最大窗口，如 1M / 512K / 200K / 128K）
  Future<void> setContextLimitTokens(int limitTokens) async {
    final isAuto = limitTokens <= 0;
    final nextLimit = isAuto ? state.modelContextLimit : limitTokens;
    state = state.copyWith(
      autoContextLimit: isAuto,
      contextTokensLimit: nextLimit,
    );
    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      try {
        final res = await TavernApiClient.instance.patchJson(
          '/api/chats/${state.remoteChatId}/settings',
          {'contextLimitTokens': isAuto ? 0 : limitTokens},
        );
        if (!mounted) return;
        state = state.copyWith(
          activeModelName:
              (res['activeModel'] ?? state.activeModelName).toString(),
          modelContextLimit:
              (res['modelContextLimit'] as num?)?.toInt() ??
                  state.modelContextLimit,
          contextTokensLimit:
              (res['contextLimitTokens'] as num?)?.toInt() ?? nextLimit,
          autoContextLimit:
              res['autoContextLimit'] as bool? ?? isAuto,
        );
      } catch (_) {}
    }
  }

  void _appendMockReplyAfter(ChatMessage userMsg, String promptKey) {
    final aiMsgId = 'ai_${DateTime.now().microsecondsSinceEpoch + 1}';
    final aiPlaceholder = ChatMessage(
      id: aiMsgId,
      role: MessageRole.assistant,
      branches: const [''],
      isStreaming: true,
      createdAt: DateTime.now(),
    );

    state = state.copyWith(
      messages: [...state.messages, userMsg, aiPlaceholder],
      isGenerating: true,
      contextTokensUsed: state.contextTokensUsed + 64,
    );

    _startMockStreamingInto(
      messageId: aiMsgId,
      branchIndex: 0,
      userPrompt: promptKey,
    );
  }

  void _startMockStreamingInto({
    required String messageId,
    required int branchIndex,
    required String userPrompt,
  }) {
    _streamSub?.cancel();
    final result = chatRepository.streamReply(
      characterId: characterId,
      userInput: userPrompt,
      variantSeed: _variantCounter++,
    );

    final buffer = StringBuffer();
    _streamSub = result.stream.listen(
      (chunk) {
        buffer.write(chunk);
        final idx = state.messages.indexWhere((m) => m.id == messageId);
        if (idx == -1) return;

        final msg = state.messages[idx];
        final branches = [...msg.branches];
        branches[branchIndex] = buffer.toString();

        final updatedList = [...state.messages]
          ..[idx] = msg.copyWith(branches: branches, isStreaming: true);
        state = state.copyWith(messages: updatedList);
      },
      onDone: () {
        final idx = state.messages.indexWhere((m) => m.id == messageId);
        if (idx != -1) {
          final msg = state.messages[idx];
          final updatedList = [...state.messages]
            ..[idx] = msg.copyWith(
              isStreaming: false,
              statusData: enableStatusBar ? result.finalStatus : null,
            );
          state = state.copyWith(
            messages: updatedList,
            isGenerating: false,
            contextTokensUsed: state.contextTokensUsed + 240,
          );
        } else {
          state = state.copyWith(isGenerating: false);
        }
      },
      onError: (_) => stopGeneration(),
    );
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    _cancelPendingStreamFlush();
    super.dispose();
  }
}

final chatSessionProvider = StateNotifierProvider.family<
    ChatSessionController, ChatSessionState, String>((ref, characterId) {
  final characters = ref.watch(characterListProvider);
  CharacterCardModel? character;
  for (final c in characters) {
    if (c.id == characterId) {
      character = c;
      break;
    }
  }
  final chatRepo = ref.watch(chatRepositoryProvider);
  final user = ref.watch(authControllerProvider).user;
  final userId = user?.id ?? 'u_guest';
  final userName = user?.nickname ?? '旅人';
  // 使用 ref.read 避免世界书详情懒加载或书库刷新时重建当前聊天会话并重复拉取服务器
  final downloadedBooks =
      ref.read(worldbookLibraryProvider).booksForUser(userId);

  return ChatSessionController(
    characterId: characterId,
    characterName: character?.name ?? '酒馆主理人',
    userName: userName,
    enableStatusBar: character?.enableStatusBar ?? true,
    chatRepository: chatRepo,
    openingMessage: character?.openingMessage ?? '你好，{{user}}，欢迎来到酒馆。',
    initialLocation: character?.initialLocation ?? '酒馆内室',
    initialAffinity: character?.initialAffinity ?? 60,
    downloadedBooks: downloadedBooks,
  );
});
