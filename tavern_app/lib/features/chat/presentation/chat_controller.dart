import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../image_gen/domain/image_gen_models.dart';
import '../../image_gen/presentation/image_gen_controller.dart';
import '../../worldbook/domain/worldbook_package.dart';
import '../../worldbook/presentation/worldbook_controller.dart';
import '../data/mock_chat_repository.dart';
import '../domain/chat_message.dart';
import '../domain/chat_novel_exporter.dart';
import '../domain/chat_studio_models.dart';
import 'widgets/chat_delights_sheets.dart';
import 'widgets/chat_inspiration_and_lore_sheets.dart';
import 'widgets/tavern_phone_and_impersonate_sheets.dart';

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
class StreamingMessagePatch {
  const StreamingMessagePatch({
    required this.messageId,
    required this.branchIndex,
    required this.content,
  });

  final String messageId;
  final int branchIndex;
  final String content;
}

@immutable
class BillingReceipt {
  const BillingReceipt({
    this.cost,
    this.balanceAfter,
    this.promptTokens,
    this.cachedTokens,
    this.completionTokens,
    this.totalTokens,
    this.model,
    required this.timestamp,
  });

  final double? cost;
  final double? balanceAfter;
  final int? promptTokens;
  final int? cachedTokens;
  final int? completionTokens;
  final int? totalTokens;
  final String? model;
  final DateTime timestamp;

  static double? _parseDouble(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.isFinite ? raw.toDouble() : null;
    final parsed = double.tryParse(raw.toString().trim());
    return (parsed != null && parsed.isFinite) ? parsed : null;
  }

  static int? _parseInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.isFinite ? raw.toInt() : null;
    return int.tryParse(raw.toString().trim());
  }

  factory BillingReceipt.fromMap(Map<dynamic, dynamic> map) {
    final modelRaw = map['model']?.toString().trim();
    return BillingReceipt(
      cost: _parseDouble(map['cost']),
      balanceAfter: _parseDouble(map['balanceAfter']),
      promptTokens: _parseInt(map['promptTokens']),
      cachedTokens: _parseInt(map['cachedTokens']),
      completionTokens: _parseInt(map['completionTokens']),
      totalTokens: _parseInt(map['totalTokens']),
      model: (modelRaw != null && modelRaw.isNotEmpty) ? modelRaw : null,
      timestamp: DateTime.now(),
    );
  }

  int? get resolvedTotalTokens {
    if (totalTokens != null && totalTokens! > 0) return totalTokens;
    if (promptTokens != null || completionTokens != null) {
      final sum = (promptTokens ?? 0) + (completionTokens ?? 0);
      return sum > 0 ? sum : null;
    }
    return null;
  }

  String formatSummary() {
    final moneyParts = <String>[
      if (cost != null) '扣费 ¥${cost!.toStringAsFixed(6)}',
      if (balanceAfter != null) '余额 ¥${balanceAfter!.toStringAsFixed(4)}',
    ];
    final tokenParts = <String>[
      if (promptTokens != null) '输入 $promptTokens',
      if (cachedTokens != null) '缓存命中 $cachedTokens',
      if (completionTokens != null) '输出 $completionTokens Token',
    ];
    final lines = <String>[
      if (moneyParts.isNotEmpty) moneyParts.join(' | '),
      if (tokenParts.isNotEmpty) tokenParts.join(' | '),
    ];
    return lines.join('\n');
  }
}

@immutable
class ChatSessionState {
  const ChatSessionState({
    required this.characterId,
    this.remoteChatId,
    this.activeTaskId,
    this.lastBilling = '',
    this.lastBillingReceipt,
    this.streamError,
    this.retry,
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
    this.groupConfig = const GroupTheaterConfig(),
    this.activeSpeakerCharacterId,
    this.activeWorldlineName = '当前主线',
    this.directorWhisper = '',
    this.bannedPhrases = const <String>[],
    this.enableAffinity = true,
    this.thinkingMode = 'follow',
    this.reasoningEffort = '',
    this.thinkingBudget = -1,
    this.completedAssistantNonce = 0,
    this.lastCompletedAssistantMessageId,
  });

  final String characterId;
  final String? remoteChatId;
  final String? activeTaskId;
  final String lastBilling;
  final BillingReceipt? lastBillingReceipt;
  final String? streamError;
  final ({String label, Future<void> Function() run})? retry;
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
  final GroupTheaterConfig groupConfig;
  final String? activeSpeakerCharacterId;
  final String activeWorldlineName;
  final String directorWhisper;
  final List<String> bannedPhrases;
  final bool enableAffinity;
  final String thinkingMode; // follow | control | disable
  final String reasoningEffort; // '' | none | minimal | low | medium | high | xhigh
  final int thinkingBudget; // -1 = 自动随档位, 0 = 关闭, >0 = 显式 Token 预算
  final int completedAssistantNonce;

  /// 当前会话生效的思考档位短标签
  String get thinkingGearLabel {
    if (thinkingMode == 'disable') return '已关闭';
    if (thinkingMode == 'control') {
      final base = switch (reasoningEffort) {
        'minimal' => '极速',
        'low' => '低',
        'medium' => '中',
        'high' => '高',
        'xhigh' => '极高',
        _ => '中',
      };
      if (thinkingBudget > 0) {
        final kLabel = thinkingBudget >= 1024 && thinkingBudget % 1024 == 0
            ? '${thinkingBudget ~/ 1024}K'
            : '$thinkingBudget';
        return '$base | $kLabel';
      }
      return base;
    }
    return '跟随预设';
  }
  final String? lastCompletedAssistantMessageId;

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
    BillingReceipt? lastBillingReceipt,
    bool clearBillingReceipt = false,
    String? streamError,
    ({String label, Future<void> Function() run})? retry,
    bool clearStreamError = false,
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
    GroupTheaterConfig? groupConfig,
    String? activeSpeakerCharacterId,
    bool clearActiveSpeaker = false,
    String? activeWorldlineName,
    String? directorWhisper,
    List<String>? bannedPhrases,
    bool? enableAffinity,
    String? thinkingMode,
    String? reasoningEffort,
    int? thinkingBudget,
    int? completedAssistantNonce,
    String? lastCompletedAssistantMessageId,
  }) {
    return ChatSessionState(
      characterId: characterId,
      remoteChatId: remoteChatId ?? this.remoteChatId,
      activeTaskId: clearActiveTask ? null : (activeTaskId ?? this.activeTaskId),
      lastBilling: lastBilling ?? this.lastBilling,
      lastBillingReceipt: clearBillingReceipt
          ? null
          : (lastBillingReceipt ?? this.lastBillingReceipt),
      streamError:
          clearStreamError ? null : (streamError ?? this.streamError),
      retry: clearStreamError ? null : (streamError == null ? this.retry : retry),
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
      groupConfig: groupConfig ?? this.groupConfig,
      activeSpeakerCharacterId: clearActiveSpeaker || clearActiveTask
          ? null
          : (activeSpeakerCharacterId ?? this.activeSpeakerCharacterId),
      activeWorldlineName: activeWorldlineName ?? this.activeWorldlineName,
      directorWhisper: directorWhisper ?? this.directorWhisper,
      bannedPhrases: bannedPhrases ?? this.bannedPhrases,
      enableAffinity: enableAffinity ?? this.enableAffinity,
      thinkingMode: thinkingMode ?? this.thinkingMode,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      thinkingBudget: thinkingBudget ?? this.thinkingBudget,
      completedAssistantNonce:
          completedAssistantNonce ?? this.completedAssistantNonce,
      lastCompletedAssistantMessageId: lastCompletedAssistantMessageId ??
          this.lastCompletedAssistantMessageId,
    );
  }
}

class ChatCheckpointSummary {
  const ChatCheckpointSummary({
    required this.id,
    required this.title,
    required this.note,
    required this.messageCount,
    required this.previewText,
    required this.createdAt,
  });

  final String id;
  final String title;
  final String note;
  final int messageCount;
  final String previewText;
  final String createdAt;

  factory ChatCheckpointSummary.fromJson(Map<String, dynamic> j) {
    return ChatCheckpointSummary(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '未命名存档').toString(),
      note: (j['note'] ?? '').toString(),
      messageCount: (j['messageCount'] as num?)?.toInt() ?? 0,
      previewText: (j['previewText'] ?? '').toString(),
      createdAt: (j['createdAt'] ?? '').toString(),
    );
  }
}

class _LocalCheckpointEntry {
  _LocalCheckpointEntry(this.summary, this.messages);
  final ChatCheckpointSummary summary;
  final List<ChatMessage> messages;
}

class ChatSessionController extends StateNotifier<ChatSessionState> {
  static List<ChatMessage> _buildInitialOpeningMessages({
    required String openingMessage,
    required List<String> alternateGreetings,
    required String characterName,
    required String userName,
    required bool enableStatusBar,
    required String initialLocation,
    required int initialAffinity,
    String id = 'msg_opening',
    int activeBranchIndex = 0,
  }) {
    final branches = <String>[
      if (openingMessage.trim().isNotEmpty)
        expandTavernMacros(
          openingMessage.trim(),
          charName: characterName,
          userName: userName,
        ),
      for (final alt in alternateGreetings)
        if (alt.trim().isNotEmpty)
          expandTavernMacros(
            alt.trim(),
            charName: characterName,
            userName: userName,
          ),
    ];
    if (branches.isEmpty) return const <ChatMessage>[];
    final safeIdx =
        activeBranchIndex.clamp(0, math.max(0, branches.length - 1)).toInt();
    return <ChatMessage>[
      ChatMessage(
        id: id,
        role: MessageRole.assistant,
        branches: branches,
        activeBranchIndex: safeIdx,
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
    ];
  }

  ChatSessionController({
    required this.characterId,
    required this.characterName,
    required this.userName,
    required this.enableStatusBar,
    required this.chatRepository,
    required this.openingMessage,
    this.alternateGreetings = const <String>[],
    required this.initialLocation,
    required this.initialAffinity,
    required List<WorldbookPackageModel> downloadedBooks,
    this.onBalanceChanged,
    this.signedIn = false,
  }) : super(
          ChatSessionState(
            characterId: characterId,
            messages: _buildInitialOpeningMessages(
              openingMessage: openingMessage,
              alternateGreetings: alternateGreetings,
              characterName: characterName,
              userName: userName,
              enableStatusBar: enableStatusBar,
              initialLocation: initialLocation,
              initialAffinity: initialAffinity,
            ),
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
    _channel = _subscriptions.state;
    _subscriptions.stateNotifier.addListener(_onChannelChanged);
    state = _withModel(state);
    unawaited(_loadBannedPhrases());
    unawaited(_loadLocalAffinityPref());
    if (_requiresRemote) {
      Future.microtask(_loadRemoteSession);
    }
  }

  static String _affinityPrefKey(String characterId) =>
      'moyu_enable_affinity_$characterId';

  Future<void> _loadLocalAffinityPref() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(_affinityPrefKey(characterId));
      if (mounted && saved != null) {
        state = state.copyWith(enableAffinity: saved);
      }
    } catch (_) {}
  }

  Future<void> setEnableAffinity(bool enabled) async {
    if (state.enableAffinity == enabled) return;
    state = state.copyWith(enableAffinity: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_affinityPrefKey(characterId), enabled);
    } catch (_) {}
    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      try {
        final res = await TavernApiClient.instance.patchJson(
          '/api/chats/${state.remoteChatId}/settings',
          {'enableAffinity': enabled},
        );
        if (!mounted) return;
        final synced = res['enableAffinity'];
        if (synced is bool && synced != state.enableAffinity) {
          state = state.copyWith(enableAffinity: synced);
        }
      } catch (_) {}
    }
  }

  Future<void> _loadBannedPhrases() async {
    final loaded = await SessionBannedPhrasesStore.load(characterId);
    if (mounted && loaded.isNotEmpty) {
      state = state.copyWith(bannedPhrases: loaded);
    }
  }

  void setDirectorWhisper(String value) {
    final trimmed = value.length > 400 ? value.substring(0, 400) : value;
    if (state.directorWhisper == trimmed) return;
    state = state.copyWith(directorWhisper: trimmed);
  }

  void setBannedPhrases(List<String> phrases) {
    final clean = phrases
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .take(24)
        .toList();
    state = state.copyWith(bannedPhrases: clean);
    unawaited(SessionBannedPhrasesStore.save(characterId, clean));
  }

  final String characterId;
  final String characterName;
  final String userName;
  final bool enableStatusBar;
  final ChatRepository chatRepository;
  final String openingMessage;
  final List<String> alternateGreetings;
  final String initialLocation;
  final int initialAffinity;
  final VoidCallback? onBalanceChanged;

  /// 流式正文局部更新通道：仅由当前正在生成的消息气泡订阅，避免每次 chunk 重建整个聊天页
  final ValueNotifier<StreamingMessagePatch?> streamingPatchNotifier =
      ValueNotifier<StreamingMessagePatch?>(null);

  final bool signedIn;
  final _subscriptions = LocalSubscriptionManager.instance;
  late LocalSubscriptionState _channel;
  String _cloudModel = '默认模型';
  int _cloudWindow = 131072;
  bool _loadingSession = false;
  bool _loadFailed = false;
  bool get _requiresRemote => signedIn || TavernApiClient.instance.hasToken ||
      state.remoteChatId != null;

  int _generationEpoch = 0;
  bool _current(int epoch) => mounted && epoch == _generationEpoch;

  ChatSessionState _withModel(ChatSessionState next, {bool resetBilling = false}) {
    final model = _channel.activeModel;
    final name = _channel.isActive ? _channel.activeModelName : _cloudModel;
    final window = model?.inferredContextTokens ?? _cloudWindow;
    final reset = resetBilling || state.activeModelName != name;
    return next.copyWith(
      activeModelName: name,
      modelContextLimit: window,
      contextTokensLimit: next.autoContextLimit ? window : next.contextTokensLimit,
      lastBilling: reset ? '' : null,
      clearBillingReceipt: reset,
    );
  }

  final ValueNotifier<ChatCostEstimate?> costEstimateNotifier =
      ValueNotifier<ChatCostEstimate?>(null);
  Timer? _costEstimateDebounce;
  String _lastCostDraft = '';

  void scheduleCostEstimate(String draftText) {
    _lastCostDraft = draftText;
    final chatId = state.remoteChatId;
    if (chatId == null || chatId.isEmpty) return;
    _costEstimateDebounce?.cancel();
    _costEstimateDebounce = Timer(const Duration(milliseconds: 450), () {
      unawaited(_fetchCostEstimate(chatId, draftText));
    });
  }

  Future<void> _fetchCostEstimate(String chatId, String draftText) async {
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/estimate',
        {'draftText': draftText},
      );
      if (state.remoteChatId != chatId) return;
      costEstimateNotifier.value = ChatCostEstimate.fromJson(res);
    } catch (_) {
      // 离线或演示会话静默跳过
    }
  }

  void _onChannelChanged() {
    scheduleCostEstimate(_lastCostDraft);
    if (!mounted) return;
    final next = _subscriptions.state;
    if (next.kind == _channel.kind &&
        next.activeModelId == _channel.activeModelId &&
        next.activeModelName == _channel.activeModelName &&
        next.needsChatGptReconnect == _channel.needsChatGptReconnect) return;
    _channel = next;
    // 转写或 prepare 尚未返回时也必须作废，避免按新通道发送旧请求。
    if (state.isGenerating) stopGeneration();
    if (!mounted) return;
    state = _withModel(state, resetBilling: true);
    if (next.needsChatGptReconnect) {
      state = state.copyWith(streamError: _reconnectHint, retry: state.retry);
    }
  }

  static const _reconnectHint = '请在模型设置中重新授权本机 ChatGPT 订阅，未切换到付费云端。';
  static const _syncError = '本机回复已生成，但暂未同步到云端（联网后将自动重试）。';
  static const List<Duration> _remoteReconnectDelays = <Duration>[
    Duration(milliseconds: 500),
    Duration(milliseconds: 1000),
    Duration(milliseconds: 2000),
    Duration(milliseconds: 3000),
    Duration(milliseconds: 4500),
    Duration(milliseconds: 6000),
  ];

  StreamSubscription<dynamic>? _streamSub;
  Timer? _streamFlushTimer;
  String? _pendingStreamContent;
  String? _pendingStreamMessageId;
  int _pendingStreamBranchIndex = 0;
  int _variantCounter = 0;

  // 跨端同步与移动端切后台断流自愈状态
  bool _isAppBackgrounded = false;
  AppLifecycleState? _lastLifecycleState;
  String? _lastSyncFingerprint;
  DateTime? _lastSilentRefreshAt;
  bool _pollingSyncState = false;
  String? _remoteStreamTaskId;
  String? _remoteStreamMessageId;
  int _remoteStreamBranchIndex = 0;
  VoidCallback? _remoteStreamOnCompleted;
  int _remoteReconnectAttempt = 0;
  Timer? _remoteReconnectTimer;
  bool _recoveringRemoteStream = false;
  ({
    String chatId,
    String messageId,
    int branchIndex,
    String rawContent,
    String status,
    Map<String, dynamic>? usageMap,
  })? _pendingLocalCommit;
  bool _flushingPendingLocalCommit = false;

  void _clearRemoteStreamTracking() {
    _remoteReconnectTimer?.cancel();
    _remoteReconnectTimer = null;
    _remoteStreamTaskId = null;
    _remoteStreamMessageId = null;
    _remoteStreamBranchIndex = 0;
    _remoteStreamOnCompleted = null;
    _remoteReconnectAttempt = 0;
    _recoveringRemoteStream = false;
  }

  /// 响应系统前后台生命周期变化：
  /// - 切后台：保留后端异步生成任务，暂停前景重连退避计时器
  /// - 回前台：若存在活跃生成任务立即向后端查询终态或无损重连 SSE；若空闲则静默拉取跨端最新对话进度
  void onAppLifecycleChanged(AppLifecycleState lifecycleState) {
    if (!mounted) return;
    if (_lastLifecycleState == lifecycleState) return;
    _lastLifecycleState = lifecycleState;

    if (lifecycleState == AppLifecycleState.paused ||
        lifecycleState == AppLifecycleState.hidden ||
        lifecycleState == AppLifecycleState.detached) {
      _isAppBackgrounded = true;
      _remoteReconnectTimer?.cancel();
      _remoteReconnectTimer = null;
      return;
    }

    if (lifecycleState == AppLifecycleState.resumed) {
      final wasBackgrounded = _isAppBackgrounded;
      _isAppBackgrounded = false;
      if (_pendingLocalCommit != null) {
        unawaited(_flushPendingLocalCommit());
      }
      if (state.isGenerating && !_isLocalStreaming) {
        final activeTaskId = _remoteStreamTaskId ?? state.activeTaskId;
        if (activeTaskId != null && activeTaskId.isNotEmpty) {
          _remoteReconnectAttempt = 0;
          if (_streamSub == null || wasBackgrounded) {
            unawaited(_recoverRemoteTask(token: _generationEpoch));
          }
          return;
        }
      }
      if (!state.isGenerating &&
          _requiresRemote &&
          TavernApiClient.instance.hasToken) {
        unawaited(refreshRemoteSession(silent: true, bypassThrottle: true));
      }
    }
  }

  // P0-4：每条消息独立的串行变更队列与递增版本号，防止快速切分支/编辑导致并发 PATCH 乱序或静默丢数据
  final Map<String, Future<void>> _messageMutationQueues =
      <String, Future<void>>{};
  final Map<String, int> _messageMutationVersions = <String, int>{};
  final Set<Future<void>> _pendingBackgroundOps = <Future<void>>{};
  int _activeMutationCount = 0;

  bool get _hasPendingMutations =>
      _activeMutationCount > 0 || _pendingBackgroundOps.isNotEmpty;

  Future<void> _trackBackgroundOp(Future<void> op) {
    _activeMutationCount++;
    late final Future<void> tracked;
    tracked = op.catchError((_) {}).whenComplete(() {
      _activeMutationCount = math.max(0, _activeMutationCount - 1);
      _pendingBackgroundOps.remove(tracked);
    });
    _pendingBackgroundOps.add(tracked);
    return tracked;
  }

  Future<void> _drainPendingMutations() async {
    for (var round = 0; round < 6; round++) {
      final pending = <Future<void>>[
        ..._messageMutationQueues.values,
        ..._pendingBackgroundOps,
      ];
      if (pending.isEmpty) break;
      await Future.wait(pending.map((f) => f.catchError((_) {})));
      if (!_hasPendingMutations) break;
    }
  }

  static bool _isEmptyInterruptedAssistantMessage(ChatMessage msg) {
    if (msg.role != MessageRole.assistant || msg.isStreaming) return false;
    if (msg.branchCount > 1) return false;
    final content = msg.content.trim();
    return content.isEmpty || content == '（已中断生成）';
  }

  Future<void> _enqueueMessageMutation(
    String messageId,
    Future<void> Function(int version) task,
  ) {
    final version = (_messageMutationVersions[messageId] ?? 0) + 1;
    _messageMutationVersions[messageId] = version;
    final previous = _messageMutationQueues[messageId] ?? Future<void>.value();
    _activeMutationCount++;
    late final Future<void> next;
    next = previous.then((_) async {
      if (!mounted) return;
      await task(version);
    });
    late final Future<void> queueEntry;
    queueEntry = next.catchError((_) {}).whenComplete(() {
      _activeMutationCount = math.max(0, _activeMutationCount - 1);
      if (identical(_messageMutationQueues[messageId], queueEntry)) {
        _messageMutationQueues.remove(messageId);
      }
    });
    _messageMutationQueues[messageId] = queueEntry;
    return next;
  }

  bool _isLatestMutation(String messageId, int version) =>
      mounted && _messageMutationVersions[messageId] == version;
  bool _isLocalStreaming = false;
  String? _localStreamChatId;
  String? _localStreamMessageId;
  int _localStreamBranchIndex = 0;
  String _localRawBuffer = '';

  static const int _initialHistoryPageSize = 60;
  static const int _olderHistoryPageSize = 50;
  static const Duration _streamPaceInterval = Duration(milliseconds: 18);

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

  static List<MemoryHitItem> _parseMemoryHits(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(MemoryHitItem.fromJson)
        .toList();
  }

  static List<WorldbookHitItem> _parseWorldbookHits(dynamic raw) {
    if (raw is! List) return const <WorldbookHitItem>[];
    return raw
        .whereType<Map>()
        .map((e) => WorldbookHitItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static List<StoryStateDiffItem> _parseStoryStateDiff(dynamic raw) {
    if (raw is! List) return const <StoryStateDiffItem>[];
    return raw
        .whereType<Map>()
        .map((e) => StoryStateDiffItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static List<MessageIllustrationItem> _parseIllustrations(dynamic raw) {
    if (raw is! List) return const <MessageIllustrationItem>[];
    return raw
        .whereType<Map>()
        .map(
          (e) => MessageIllustrationItem.fromJson(Map<String, dynamic>.from(e)),
        )
        .where((e) => e.url.isNotEmpty)
        .toList();
  }

  static PluginCleanReport? _parsePluginCleanReport(dynamic raw) {
    if (raw is! Map) return null;
    final parsed = PluginCleanReport.fromJson(Map<String, dynamic>.from(raw));
    if (parsed.totalHits <= 0) return null;
    return parsed;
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
      worldbookHits: _parseWorldbookHits(m['worldbookHits']),
      memoryHits: _parseMemoryHits(m['memoryHits']),
      storyStateDiff: _parseStoryStateDiff(m['storyStateDiff']),
      illustrations: _parseIllustrations(m['illustrations']),
      inlineImagePrompt: (m['inlineImagePrompt'] ?? '').toString(),
      pluginCleanReport: _parsePluginCleanReport(m['pluginCleanReport']),
      speakerCharacterId: m['speakerCharacterId']?.toString(),
      speakerName: m['speakerName']?.toString(),
      speakerAvatar: m['speakerAvatar']?.toString(),
      speakerAccentHex: m['speakerAccentHex']?.toString(),
      isHidden: m['isHidden'] == true,
      voiceDurationSec: (m['voiceDurationSec'] as num?)?.toInt(),
      createdAt: DateTime.tryParse((m['createdAt'] ?? '').toString()) ??
          DateTime.now(),
    );
  }

  void appendMessageIllustration(
    String messageId,
    MessageIllustrationItem item,
  ) {
    final updated = state.messages.map((m) {
      if (m.id != messageId) return m;
      final existing = m.illustrations.where((e) => e.id != item.id).toList();
      return m.copyWith(illustrations: [...existing, item]);
    }).toList();
    state = state.copyWith(messages: updated);
  }

  void replaceMessageIllustrations(
    String messageId,
    List<MessageIllustrationItem> items,
  ) {
    final updated = state.messages.map((m) {
      if (m.id != messageId) return m;
      return m.copyWith(illustrations: items);
    }).toList();
    state = state.copyWith(messages: updated);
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
        tokenBudget: (item['tokenBudget'] as num?)?.toInt() ?? 16384,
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

  Future<void> refreshRemoteSession({
    bool silent = false,
    bool bypassThrottle = false,
  }) =>
      _loadRemoteSession(silent: silent, bypassThrottle: bypassThrottle);

  /// 超轻量跨端同步探针：定期检查另一端（如手机/电脑）是否有新进度、存档读档、切世界线或正在生成的任务。
  Future<void> checkForRemoteUpdates() async {
    if (!mounted ||
        _loadingSession ||
        _pollingSyncState ||
        _hasPendingMutations ||
        state.isGenerating ||
        _isAppBackgrounded ||
        !_requiresRemote ||
        !TavernApiClient.instance.hasToken) {
      return;
    }
    if (_pendingLocalCommit != null) {
      await _flushPendingLocalCommit();
    }
    final chatId = state.remoteChatId;
    if (chatId == null || chatId.isEmpty) {
      await _loadRemoteSession(silent: true, bypassThrottle: true);
      return;
    }
    _pollingSyncState = true;
    try {
      final probe = await TavernApiClient.instance.getChatSyncState(chatId);
      if (!mounted || state.isGenerating || _isAppBackgrounded) return;
      final remoteFp = (probe['syncFingerprint'] ?? '').toString();
      final remoteActiveTask = probe['activeTask'];
      final hasActiveTask = remoteActiveTask is Map &&
          (remoteActiveTask['taskId']?.toString().isNotEmpty ?? false);
      final changed = remoteFp.isNotEmpty && remoteFp != _lastSyncFingerprint;
      if (changed || hasActiveTask) {
        await _loadRemoteSession(silent: true, bypassThrottle: true);
      }
    } catch (_) {
      // 定时轻量探针失败静默跳过，避免打扰当前阅读
    } finally {
      _pollingSyncState = false;
    }
  }

  Future<String?> _ensureRemoteChatId() async {
    if (state.remoteChatId != null && state.remoteChatId!.isNotEmpty) {
      return state.remoteChatId;
    }
    if (_requiresRemote && TavernApiClient.instance.hasToken) {
      await _loadRemoteSession(bypassThrottle: true);
      if (!mounted) return null;
      return state.remoteChatId;
    }
    return null;
  }

  static bool _messagesEquivalent(List<ChatMessage> a, List<ChatMessage> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final ma = a[i];
      final mb = b[i];
      if (ma.id != mb.id ||
          ma.role != mb.role ||
          ma.activeBranchIndex != mb.activeBranchIndex ||
          ma.isStreaming != mb.isStreaming ||
          ma.branches.length != mb.branches.length ||
          ma.illustrations.length != mb.illustrations.length ||
          ma.inlineImagePrompt != mb.inlineImagePrompt) {
        return false;
      }
      for (var j = 0; j < ma.branches.length; j++) {
        if (ma.branches[j] != mb.branches[j]) return false;
      }
    }
    return true;
  }

  Future<void> _loadRemoteSession({
    bool silent = false,
    bool bypassThrottle = false,
    bool force = false,
  }) async {
    if (!mounted || _loadingSession || (!force && state.isGenerating)) return;
    if (silent && !force && _hasPendingMutations) return;
    if (!_requiresRemote || !TavernApiClient.instance.hasToken) return;
    if (silent &&
        !bypassThrottle &&
        state.remoteChatId != null &&
        _lastSilentRefreshAt != null &&
        DateTime.now().difference(_lastSilentRefreshAt!) <
            const Duration(seconds: 2)) {
      return;
    }
    if (silent) {
      _lastSilentRefreshAt = DateTime.now();
    }
    _loadingSession = true;
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/chats/by-character/$characterId?limit=$_initialHistoryPageSize',
      );
      if (!mounted || (!force && state.isGenerating)) return;
      final chatObj = res['chat'] as Map<String, dynamic>?;
      if ((chatObj?['id']?.toString() ?? '').isEmpty) {
        throw const FormatException('缺少会话标识');
      }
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

      // 若用户之前向上翻页加载过更早楼层且仍处于同一世界线，静默同步时保留已加载前缀避免跳动
      List<ChatMessage> mergedMsgs = parsedMsgs;
      var effectiveOldestSeq = oldestSeq;
      var effectiveHasMore = hasMore;
      if (silent &&
          rawMsgs is List &&
          parsedMsgs.isNotEmpty &&
          state.messages.length > parsedMsgs.length &&
          state.oldestSeq > 0 &&
          oldestSeq > state.oldestSeq) {
        final anchorId = parsedMsgs.first.id;
        final anchorIdx = state.messages.indexWhere((m) => m.id == anchorId);
        if (anchorIdx > 0) {
          final prefix = state.messages.sublist(0, anchorIdx);
          mergedMsgs = <ChatMessage>[...prefix, ...parsedMsgs];
          effectiveOldestSeq = state.oldestSeq;
          effectiveHasMore = state.hasMoreHistory;
        }
      }

      final activeTaskObj = res['activeTask'] is Map
          ? Map<String, dynamic>.from(res['activeTask'] as Map)
          : null;
      final activeTaskId = (activeTaskObj?['taskId'] ?? '').toString().trim();
      final activeTaskMsgId =
          (activeTaskObj?['messageId'] ?? '').toString().trim();
      final activeTaskBranch =
          (activeTaskObj?['branchIndex'] as num?)?.toInt() ?? 0;
      final hasAttachableActiveTask = activeTaskId.isNotEmpty &&
          activeTaskMsgId.isNotEmpty &&
          mergedMsgs.any((m) => m.id == activeTaskMsgId);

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

      _cloudModel = chatObj?['activeModel']?.toString() ?? _cloudModel;
      _cloudWindow = (chatObj?['modelContextLimit'] as num?)?.toInt() ?? _cloudWindow;
      final remoteSyncFp = (chatObj?['syncFingerprint'] ?? '').toString();
      if (remoteSyncFp.isNotEmpty) {
        _lastSyncFingerprint = remoteSyncFp;
      }
      final remoteWorldlineName =
          (chatObj?['activeWorldlineName'] ?? '').toString().trim();
      _loadFailed = false;
      final pending = state.retry;
      final finalMessages = rawMsgs is List
          ? (_messagesEquivalent(state.messages, mergedMsgs)
              ? state.messages
              : mergedMsgs)
          : state.messages;

      state = _withModel(state.copyWith(
        clearStreamError: pending?.label == '重新加载' ||
            pending?.label == '继续同步' ||
            hasAttachableActiveTask,
        streamError: pending?.label == '重新发送' ? '会话已就绪，请重新发送。' : null,
        retry: pending,
        remoteChatId: chatObj?['id']?.toString(),
        activeTaskId: hasAttachableActiveTask ? activeTaskId : null,
        clearActiveTask: !hasAttachableActiveTask,
        isGenerating: hasAttachableActiveTask,
        temperature:
            (chatObj?['temperature'] as num?)?.toDouble() ?? state.temperature,
        presetId: (chatObj?['presetId'] ?? state.presetId).toString(),
        presetName: (chatObj?['presetName'] ?? state.presetName).toString(),
        contextTokensLimit:
            (chatObj?['contextLimitTokens'] as num?)?.toInt() ??
                state.contextTokensLimit,
        autoContextLimit:
            chatObj?['autoContextLimit'] as bool? ?? state.autoContextLimit,
        contextTokensUsed:
            (chatObj?['contextTokensUsed'] as num?)?.toInt() ??
                state.contextTokensUsed,
        enableAffinity:
            chatObj?['enableAffinity'] as bool? ?? state.enableAffinity,
        thinkingMode:
            (chatObj?['thinkingMode'] ?? state.thinkingMode).toString(),
        reasoningEffort:
            (chatObj?['reasoningEffort'] ?? state.reasoningEffort).toString(),
        thinkingBudget: (chatObj?['thinkingBudget'] as num?)?.toInt() ??
            state.thinkingBudget,
        activeWorldlineName: remoteWorldlineName.isNotEmpty
            ? remoteWorldlineName
            : state.activeWorldlineName,
        messages: finalMessages,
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
        hasMoreHistory: effectiveHasMore,
        isLoadingMore: false,
        oldestSeq: effectiveOldestSeq,
        totalMessages:
            totalMessages > 0 ? totalMessages : finalMessages.length,
      ));
      if (hasAttachableActiveTask) {
        _subscribeRemoteSse(
          taskId: activeTaskId,
          messageId: activeTaskMsgId,
          branchIndex: activeTaskBranch,
        );
      }
      if (!silent) {
        scheduleCostEstimate('');
        unawaited(refreshGroupConfig());
      }
    } catch (_) {
      if (!mounted) return;
      if (silent && state.remoteChatId != null && state.remoteChatId!.isNotEmpty) {
        // 已成功加载过会话时，后台静默同步偶发失败不覆写当前正常界面
        return;
      }
      _loadFailed = true;
      state = state.copyWith(
        streamError: '会话加载失败，请检查连接后重试。',
        retry: state.retry ?? (label: '重新加载', run: refreshRemoteSession),
      );
    } finally {
      _loadingSession = false;
    }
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
        state = state.copyWith(
          isLoadingMore: false,
          streamError: '加载更早历史失败，请检查网络连接后重试。',
          retry: (label: '重试加载历史', run: loadOlderMessages),
        );
      }
    }
  }

  Future<bool> sendUserMessage(
    String rawText, {
    List<String> mentionedCharacterIds = const <String>[],
    String directorInstruction = '',
  }) {
    final text = rawText.trim();
    if (text.isEmpty) return Future.value(false);
    if (state.groupConfig.isGroupActive &&
        state.remoteChatId != null &&
        TavernApiClient.instance.hasToken) {
      return sendGroupTurn(
        content: text,
        mentionedCharacterIds: mentionedCharacterIds,
        directorInstruction: directorInstruction,
      );
    }
    return _generate(text: text);
  }

  Future<bool> sendVoiceMessage({
    required int durationSec,
    String? filePath,
  }) =>
      _generate(voiceSeconds: durationSec.clamp(1, 60), voicePath: filePath);

  Future<bool> regenerateLastAssistantMessage() => _generate();

  Future<void> _abortTask(String? id) {
    if (id == null || id.isEmpty || !TavernApiClient.instance.hasToken) {
      return Future<void>.value();
    }
    return _trackBackgroundOp(() async {
      for (var attempt = 0; attempt < 2; attempt++) {
        if (!TavernApiClient.instance.hasToken) return;
        try {
          await TavernApiClient.instance.postJson('/api/tasks/$id/abort', const {});
          return;
        } on ApiException catch (e) {
          if (e.statusCode == 404) return;
        } catch (_) {}
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }
    }());
  }

  /// 若用户在发送请求尚在网络往返时就点击了停止，立即中止并清理服务端已落库的孤儿消息，
  /// 彻底避免前端看不见的幽灵用户消息残留在数据库里劫持后续生成。
  Future<void> _cleanupOrphanServerTurn({
    required bool regenerate,
    required String? taskId,
    required Map<String, dynamic> response,
  }) async {
    final assistantObj = response['assistantMessage'];
    final userObj = response['userMessage'];
    final orphanAiId = assistantObj is Map ? assistantObj['id']?.toString().trim() : null;
    final orphanUserId =
        (!regenerate && userObj is Map) ? userObj['id']?.toString().trim() : null;
    _lastSyncFingerprint = null;
    if (taskId != null && taskId.isNotEmpty) {
      await _abortTask(taskId);
    }
    if (!TavernApiClient.instance.hasToken) return;
    final idsToDelete = <String>[
      if (!regenerate && orphanAiId != null && orphanAiId.isNotEmpty) orphanAiId,
      if (orphanUserId != null && orphanUserId.isNotEmpty) orphanUserId,
    ];
    for (final id in idsToDelete) {
      try {
        await TavernApiClient.instance.deleteJson('/api/messages/$id');
      } on ApiException catch (e) {
        if (e.statusCode == 404) continue;
      } catch (_) {}
    }
  }

  Future<bool> _generate({
    String? text,
    int? voiceSeconds,
    String? voicePath,
  }) async {
    if (!mounted || state.isGenerating) return false;
    final regenerate = text == null && voiceSeconds == null;
    if (regenerate &&
        (state.messages.isEmpty ||
            state.messages.last.role != MessageRole.assistant)) {
      return false;
    }

    final retry = (
      label: regenerate ? '重新生成' : '重新发送',
      run: () async {
        await _generate(
          text: text,
          voiceSeconds: voiceSeconds,
          voicePath: voicePath,
        );
      },
    );
    final sub = _subscriptions.state;
    if (sub.needsChatGptReconnect) {
      state = state.copyWith(streamError: _reconnectHint, retry: retry);
      return false;
    }
    final api = TavernApiClient.instance;
    final chatId = state.remoteChatId;
    if (_requiresRemote &&
        (chatId == null || !api.hasToken || _loadingSession || _loadFailed)) {
      state = state.copyWith(
        streamError: _loadFailed ? '会话加载失败，正在重试加载。' : '会话正在加载，请稍后重试。',
        retry: retry,
      );
      if (!_loadingSession && api.hasToken) unawaited(_loadRemoteSession());
      return false;
    }

    final epoch = ++_generationEpoch;
    _cancelPendingStreamFlush();
    _localRawBuffer = '';
    streamingPatchNotifier.value = null;
    state = state.copyWith(
      isGenerating: true,
      clearStreamError: true,
      clearActiveTask: true,
    );
    if (chatId != null && _hasPendingMutations) {
      await _drainPendingMutations();
    }
    if (!_current(epoch)) return false;
    var content = text ?? '[语音消息 $voiceSeconds"]';
    final activeWhisper = regenerate ? '' : state.directorWhisper.trim();
    final activeBanned = state.bannedPhrases;
    if (chatId == null) {
      if (regenerate) {
        _regenerateOffline(state.messages.last);
      } else {
        if (activeWhisper.isNotEmpty) {
          state = state.copyWith(directorWhisper: '');
        }
        _sendOffline(content, voiceSeconds, voicePath);
      }
      return true;
    }

    if (voiceSeconds != null && voicePath != null && voicePath.isNotEmpty) {
      try {
        content = (await api.uploadVoiceForAsr(voicePath)).trim();
        if (!_current(epoch)) return false;
        if (content.isEmpty) throw const FormatException('未识别到语音');
      } catch (_) {
        if (!_current(epoch)) return false;
        state = state.copyWith(
          isGenerating: false,
          streamError: '语音转写失败，请重新发送。',
          retry: retry,
        );
        return false;
      }
    }

    final local = sub.isActive;
    final path = '/api/chats/$chatId/${regenerate ? 'regenerate' : 'messages'}';
    String? taskId;
    // 追踪本次提交请求及其可能触发的孤儿清理：若请求尚在飞行中被停止且用户秒发下一条，
    // 下一轮 _drainPendingMutations 会等待孤儿彻底清理后再发出新请求。
    final submitCompleter = Completer<void>();
    unawaited(_trackBackgroundOp(submitCompleter.future));
    try {
      final payload = <String, dynamic>{
        if (!regenerate) 'content': content,
        if (voiceSeconds != null) 'voiceDurationSec': voiceSeconds,
        if (!regenerate && activeWhisper.isNotEmpty)
          'directorWhisper': activeWhisper,
        if (!regenerate && activeBanned.isNotEmpty)
          'bannedPhrases': activeBanned,
        if (local) 'localModel': sub.activeModelId,
        if (local && sub.activeModel != null)
          'localContextLimit': sub.activeModel!.inferredContextTokens,
      };
      final res = local
          ? await api.postJson('$path/prepare', payload)
          : await api.postChatRequest(path, payload);
      taskId = res['taskId']?.toString();
      if (!_current(epoch)) {
        await _cleanupOrphanServerTurn(
          regenerate: regenerate,
          taskId: taskId,
          response: res,
        );
        return false;
      }
      if (!submitCompleter.isCompleted) submitCompleter.complete();
      if (!local && (taskId == null || taskId.isEmpty)) {
        throw const FormatException('缺少任务标识');
      }
      final assistant = _parseServerMessage(
        res['assistantMessage'] as Map<String, dynamic>,
      );
      final branch =
          (res['branchIndex'] as num?)?.toInt() ?? assistant.activeBranchIndex;
      final messages = [...state.messages];
      if (regenerate) {
        messages.removeLast();
      } else {
        var user =
            _parseServerMessage(res['userMessage'] as Map<String, dynamic>);
        if (voicePath != null) {
          user = ChatMessage(
            id: user.id,
            role: user.role,
            branches: user.branches,
            voiceDurationSec: voiceSeconds,
            voiceFilePath: voicePath,
            createdAt: user.createdAt,
          );
        }
        messages.add(user);
      }
      messages.add(
        assistant.copyWith(activeBranchIndex: branch, isStreaming: true),
      );
      state = state.copyWith(
        messages: messages,
        activeTaskId: taskId,
        directorWhisper: !regenerate ? '' : null,
        contextTokensUsed: (res['contextTokensUsed'] as num?)?.toInt(),
        contextTokensLimit: (res['contextLimitTokens'] as num?)?.toInt(),
      );
      if (!_current(epoch)) return true;
      if (local) {
        _startLocalSubscriptionStream(
          chatId: chatId,
          messageId: assistant.id,
          branchIndex: branch,
          promptMessages: _parsePromptMessages(res['promptMessages']),
        );
      } else {
        _subscribeRemoteSse(
          taskId: taskId!,
          messageId: assistant.id,
          branchIndex: branch,
        );
      }
      return true;
    } catch (_) {
      if (!_current(epoch)) return false;
      _abortTask(taskId);
      final started =
          state.messages.isNotEmpty && state.messages.last.isStreaming;
      state = state.copyWith(
        messages: started ? _mergeBufferedStreamIntoMessages() : null,
        isGenerating: false,
        clearActiveTask: true,
        streamError: local
            ? '本机订阅请求失败，草稿已为你保留，请检查连接后重试。'
            : regenerate
                ? '重新生成请求失败，请稍后重试。'
                : '发送请求失败，你的内容已保留在输入框中，请检查网络后重试。',
        retry: started ? _regenerateRetry : retry,
      );
      return started;
    } finally {
      if (!submitCompleter.isCompleted) submitCompleter.complete();
    }
  }

  ({String label, Future<void> Function() run}) get _regenerateRetry => (
        label: '重新生成',
        run: () async {
          await regenerateLastAssistantMessage();
        },
      );

  void _sendOffline(String text, int? seconds, String? path) {
    final userMsg = ChatMessage(
      id: 'user_${DateTime.now().microsecondsSinceEpoch}',
      role: MessageRole.user,
      branches: [text],
      voiceDurationSec: seconds,
      voiceFilePath: path,
      createdAt: DateTime.now(),
    );
    if (!_channel.isActive) {
      _appendMockReplyAfter(userMsg, seconds == null ? text : 'voice_message_${seconds}s');
      return;
    }
    final aiMsg = ChatMessage(
      id: 'ai_${DateTime.now().microsecondsSinceEpoch}',
      role: MessageRole.assistant,
      branches: const [''],
      createdAt: DateTime.now(),
      isStreaming: true,
    );
    final history = [...state.messages, userMsg];
    state = state.copyWith(messages: [...history, aiMsg]);
    _startLocalSubscriptionStream(
      chatId: null,
      messageId: aiMsg.id,
      branchIndex: 0,
      promptMessages: _buildOfflineLocalPromptMessages(history),
    );
  }

  List<Map<String, String>> _parsePromptMessages(dynamic raw) {
    if (raw is! List) return const [];
    final out = <Map<String, String>>[];
    for (final item in raw) {
      if (item is Map) {
        final role = (item['role'] ?? 'user').toString();
        final content = (item['content'] ?? '').toString();
        if (content.isNotEmpty) {
          out.add({'role': role, 'content': content});
        }
      }
    }
    return out;
  }

  List<Map<String, String>> _buildOfflineLocalPromptMessages(
    List<ChatMessage> history,
  ) {
    final msgs = <Map<String, String>>[
      {
        'role': 'system',
        'content': '你正在进行沉浸式角色扮演，扮演角色「$characterName」，与旅人「$userName」互动。'
            '动作与环境直接用自然段落正文书写，台词使用「直角引号」，内心独白可用括号呈现。',
      },
    ];
    for (final m in history) {
      final text = m.content.trim();
      if (text.isEmpty) continue;
      msgs.add({
        'role': m.role == MessageRole.user ? 'user' : 'assistant',
        'content': text,
      });
    }
    return msgs;
  }

  void _startLocalSubscriptionStream({
    required String? chatId,
    required String messageId,
    required int branchIndex,
    required List<Map<String, String>> promptMessages,
  }) {
    _streamSub?.cancel();
    _cancelPendingStreamFlush();
    final token = _generationEpoch;
    streamingPatchNotifier.value = null;
    _isLocalStreaming = true;
    _localStreamChatId = chatId;
    _localStreamMessageId = messageId;
    _localStreamBranchIndex = branchIndex;
    _localRawBuffer = '';

    Future<void> finishStream({
      required String status,
      Map<String, dynamic>? usageMap,
      String? errorMessage,
      bool atCapacity = false,
    }) async {
      if (!_current(token)) return;
      _isLocalStreaming = false;
      final raw = _localRawBuffer;
      var finalContent = stripPartialLocalStatusForDisplay(raw);
      String? syncError;
      CharacterStatusData? statusObj;

      if (status == 'error' && finalContent.isEmpty) {
        finalContent = '生成异常：${errorMessage ?? '本机订阅生成失败'}';
      }

      var committedInlinePrompt = '';
      PluginCleanReport? committedCleanReport;
      if (chatId != null) {
        final rawPayload = raw.isNotEmpty ? raw : finalContent;
        final committed = await _commitLocalReplyWithRetry(
          chatId: chatId,
          messageId: messageId,
          branchIndex: branchIndex,
          rawContent: rawPayload,
          status: status,
          usageMap: usageMap,
        );
        if (!_current(token)) return;
        if (committed != null) {
          _pendingLocalCommit = null;
          _lastSyncFingerprint = null;
          final committedText = (committed['content'] ?? '').toString();
          if (committedText.isNotEmpty) {
            finalContent = committedText;
          }
          statusObj = _parseStatus(committed['statusData']);
          committedInlinePrompt =
              (committed['inlineImagePrompt'] ?? '').toString();
          committedCleanReport =
              _parsePluginCleanReport(committed['pluginCleanReport']);
        } else {
          _pendingLocalCommit = (
            chatId: chatId,
            messageId: messageId,
            branchIndex: branchIndex,
            rawContent: rawPayload,
            status: status,
            usageMap: usageMap,
          );
          syncError = _syncError;
        }
      }

      if (!_current(token)) return;
      final updated = _mergeBufferedStreamIntoMessages(
        messageId: messageId,
        branchIndex: branchIndex,
        overrideContent: finalContent,
        statusData: statusObj,
        inlineImagePrompt: committedInlinePrompt,
        pluginCleanReport: committedCleanReport,
        markNotStreaming: true,
      );
      _cancelPendingStreamFlush();
      streamingPatchNotifier.value = null;

      final receipt = (usageMap != null && usageMap.isNotEmpty)
          ? BillingReceipt.fromMap({
              ...usageMap,
              'model': _subscriptions.state.activeModelId,
            })
          : null;
      final realTokens = receipt?.resolvedTotalTokens;
      final estimatedTokens = state.contextTokensUsed +
          (finalContent.length * 0.6).round().clamp(16, 4000);

      ({String label, Future<void> Function() run})? retryAction;
      if (syncError != null) {
        retryAction = (
          label: '立即同步云端',
          run: () async {
            await _flushPendingLocalCommit();
          },
        );
      } else if (status == 'error') {
        final fallback =
            atCapacity ? _subscriptions.state.suggestFallbackModel() : null;
        if (fallback != null) {
          retryAction = (
            label: '切到 ${fallback.name} 重试',
            run: () async {
              _subscriptions.selectModel(fallback);
              await regenerateLastAssistantMessage();
            },
          );
        } else {
          retryAction = _regenerateRetry;
        }
      }

      final completedCleanly = status == 'done' && syncError == null;
      state = state.copyWith(
        lastBilling: receipt?.formatSummary() ?? state.lastBilling,
        lastBillingReceipt: receipt ?? state.lastBillingReceipt,
        messages: updated,
        isGenerating: false,
        clearActiveTask: true,
        streamError: syncError ?? errorMessage,
        retry: retryAction,
        clearStreamError: syncError == null && status != 'error',
        contextTokensUsed:
            (realTokens != null && realTokens > 0) ? realTokens : estimatedTokens,
        completedAssistantNonce: completedCleanly
            ? state.completedAssistantNonce + 1
            : state.completedAssistantNonce,
        lastCompletedAssistantMessageId:
            completedCleanly ? messageId : state.lastCompletedAssistantMessageId,
      );

      if (_subscriptions.state.isGemini) {
        unawaited(_subscriptions.refreshGeminiQuota());
      }
    }

    var completed = false;
    _streamSub = _subscriptions
        .streamCompletion(promptMessages)
        .listen(
      (event) {
        if (completed || !_current(token)) return;
        if (event.done) {
          completed = true;
          unawaited(finishStream(status: 'done', usageMap: event.usage));
          return;
        }
        final delta = event.textDelta ?? '';
        if (delta.isEmpty) return;
        _localRawBuffer += delta;
        final visible = stripPartialLocalStatusForDisplay(_localRawBuffer);
        _pendingStreamContent = visible;
        _pendingStreamMessageId = messageId;
        _pendingStreamBranchIndex = branchIndex;
        _scheduleStreamPace(token);
      },
      onError: (Object err) {
        if (completed || !_current(token)) return;
        completed = true;
        final msg = err.toString();
        final isCap = (err is LocalSubscriptionException && err.atCapacity) ||
            isSubscriptionCapacityErrorText(msg);
        unawaited(
          finishStream(
            status: 'error',
            errorMessage: msg,
            atCapacity: isCap,
          ),
        );
      },
      onDone: () {
        if (completed || !_current(token)) return;
        completed = true;
        unawaited(finishStream(status: 'done'));
      },
    );
  }

  void _cancelPendingStreamFlush() {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _pendingStreamContent = null;
    _pendingStreamMessageId = null;
  }

  void _scheduleStreamPace(int token) {
    if (_streamFlushTimer != null || !mounted) return;
    if (streamingPatchNotifier.value == null) {
      _stepPendingStreamFlush(token);
      return;
    }
    _streamFlushTimer = Timer(_streamPaceInterval, () {
      _streamFlushTimer = null;
      if (!_current(token)) return;
      _stepPendingStreamFlush(token);
    });
  }

  void _stepPendingStreamFlush(int token) {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    if (!mounted || !_current(token)) return;
    final target = _pendingStreamContent;
    final msgId = _pendingStreamMessageId;
    final branchIdx = _pendingStreamBranchIndex;
    if (target == null || msgId == null) return;

    final current = streamingPatchNotifier.value;
    final shown = (current != null &&
            current.messageId == msgId &&
            current.branchIndex == branchIdx)
        ? current.content
        : '';

    String nextContent;
    var caughtUp = true;
    if (target.startsWith(shown) && target.length > shown.length) {
      final remaining = target.length - shown.length;
      final step = remaining <= 12
          ? math.min(remaining, 3)
          : (remaining <= 60
              ? math.max(3, (remaining / 8).ceil())
              : math.max(8, (remaining / 5).ceil()));
      var nextEnd = math.min(target.length, shown.length + step);
      if (nextEnd < target.length) {
        final code = target.codeUnitAt(nextEnd - 1);
        if (code >= 0xD800 && code <= 0xDBFF) {
          nextEnd++;
        }
      }
      nextContent = target.substring(0, nextEnd);
      caughtUp = nextEnd >= target.length;
    } else {
      nextContent = target;
      caughtUp = true;
    }

    if (caughtUp) {
      _pendingStreamContent = null;
      _pendingStreamMessageId = null;
    }

    if (current == null ||
        current.messageId != msgId ||
        current.branchIndex != branchIdx ||
        current.content != nextContent) {
      streamingPatchNotifier.value = StreamingMessagePatch(
        messageId: msgId,
        branchIndex: branchIdx,
        content: nextContent,
      );
    }

    if (!caughtUp && mounted && _current(token)) {
      _streamFlushTimer = Timer(_streamPaceInterval, () {
        _streamFlushTimer = null;
        if (!_current(token)) return;
        _stepPendingStreamFlush(token);
      });
    }
  }

  List<ChatMessage> _mergeBufferedStreamIntoMessages({
    String? messageId,
    int? branchIndex,
    String? overrideContent,
    CharacterStatusData? statusData,
    List<StoryStateDiffItem>? storyStateDiff,
    String? inlineImagePrompt,
    PluginCleanReport? pluginCleanReport,
    bool markNotStreaming = true,
  }) {
    final activePatch = streamingPatchNotifier.value;
    final targetId =
        messageId ?? _pendingStreamMessageId ?? activePatch?.messageId;
    final targetBranch = branchIndex ??
        (_pendingStreamMessageId != null
            ? _pendingStreamBranchIndex
            : activePatch?.branchIndex);
    final bufferedContent = overrideContent ??
        _pendingStreamContent ??
        (activePatch != null && activePatch.messageId == targetId
            ? activePatch.content
            : null);

    var changed = false;
    final updated = state.messages.map((m) {
      if (targetId != null && m.id == targetId) {
        final bIdx = targetBranch ?? m.activeBranchIndex;
        final branches = [...m.branches];
        while (branches.length <= bIdx) {
          branches.add('');
        }
        if (bufferedContent != null && bufferedContent.isNotEmpty) {
          branches[bIdx] = bufferedContent;
        } else if (overrideContent != null) {
          branches[bIdx] = overrideContent;
        }
        changed = true;
        return m.copyWith(
          branches: branches,
          isStreaming: markNotStreaming ? false : m.isStreaming,
          statusData: statusData ?? m.statusData,
          storyStateDiff: (storyStateDiff != null && storyStateDiff.isNotEmpty)
              ? storyStateDiff
              : m.storyStateDiff,
          inlineImagePrompt:
              (inlineImagePrompt != null && inlineImagePrompt.isNotEmpty)
                  ? inlineImagePrompt
                  : m.inlineImagePrompt,
          pluginCleanReport: pluginCleanReport ?? m.pluginCleanReport,
        );
      }
      if (markNotStreaming && m.isStreaming) {
        changed = true;
        return m.copyWith(isStreaming: false);
      }
      return m;
    }).toList();

    return changed ? updated : state.messages;
  }

  Future<Map<String, dynamic>?> _commitLocalReplyWithRetry({
    required String chatId,
    required String messageId,
    required int branchIndex,
    required String rawContent,
    required String status,
    Map<String, dynamic>? usageMap,
  }) async {
    const retryDelays = <Duration>[
      Duration.zero,
      Duration(milliseconds: 1200),
      Duration(milliseconds: 2500),
    ];
    for (final delay in retryDelays) {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      if (!mounted || !TavernApiClient.instance.hasToken) return null;
      try {
        return await TavernApiClient.instance.postJson(
          '/api/chats/$chatId/messages/$messageId/commit-local',
          {
            'branchIndex': branchIndex,
            'rawContent': rawContent,
            'status': status,
            if (usageMap != null) 'usage': usageMap,
          },
        );
      } catch (_) {
        // 移动端唤醒瞬间网络未稳时自动退避重试
      }
    }
    return null;
  }

  Future<void> _flushPendingLocalCommit() async {
    final pending = _pendingLocalCommit;
    if (pending == null ||
        _flushingPendingLocalCommit ||
        !mounted ||
        !TavernApiClient.instance.hasToken) {
      return;
    }
    _flushingPendingLocalCommit = true;
    try {
      final committed = await _commitLocalReplyWithRetry(
        chatId: pending.chatId,
        messageId: pending.messageId,
        branchIndex: pending.branchIndex,
        rawContent: pending.rawContent,
        status: pending.status,
        usageMap: pending.usageMap,
      );
      if (!mounted || committed == null) return;
      _pendingLocalCommit = null;
      _lastSyncFingerprint = null;
      final committedText = (committed['content'] ?? '').toString();
      final statusObj = _parseStatus(committed['statusData']);
      final inlinePrompt = (committed['inlineImagePrompt'] ?? '').toString();
      final cleanReport =
          _parsePluginCleanReport(committed['pluginCleanReport']);
      final updated = _mergeBufferedStreamIntoMessages(
        messageId: pending.messageId,
        branchIndex: pending.branchIndex,
        overrideContent: committedText.isNotEmpty ? committedText : null,
        statusData: statusObj,
        inlineImagePrompt: inlinePrompt,
        pluginCleanReport: cleanReport,
        markNotStreaming: true,
      );
      state = state.copyWith(
        messages: updated,
        clearStreamError: state.streamError == _syncError,
      );
    } finally {
      _flushingPendingLocalCommit = false;
    }
  }

  void _subscribeRemoteSse({
    required String taskId,
    required String messageId,
    required int branchIndex,
    VoidCallback? onCompleted,
  }) {
    _streamSub?.cancel();
    _streamSub = null;
    _remoteReconnectTimer?.cancel();
    _remoteReconnectTimer = null;
    _cancelPendingStreamFlush();
    streamingPatchNotifier.value = null;

    _remoteStreamTaskId = taskId;
    _remoteStreamMessageId = messageId;
    _remoteStreamBranchIndex = branchIndex;
    _remoteStreamOnCompleted = onCompleted;
    _remoteReconnectAttempt = 0;
    _recoveringRemoteStream = false;

    _openRemoteSseSubscription(
      token: _generationEpoch,
      taskId: taskId,
      messageId: messageId,
      branchIndex: branchIndex,
      onCompleted: onCompleted,
    );
  }

  void _openRemoteSseSubscription({
    required int token,
    required String taskId,
    required String messageId,
    required int branchIndex,
    VoidCallback? onCompleted,
  }) {
    _streamSub?.cancel();
    _streamSub = null;
    var receivedTerminalEvent = false;

    void handleUnexpectedDisconnect() {
      if (!_current(token) || receivedTerminalEvent) return;
      if (!state.isGenerating) return;
      receivedTerminalEvent = true;
      _streamSub = null;
      // 手机切后台导致的断流不要立刻判失败：后端仍在独立续写并持久化；
      // 留在后台则静默等待回前台时一键恢复；前台抖动首探零延迟直查任务终态，失败再指数退避重连。
      if (_isAppBackgrounded) return;
      if (_remoteReconnectAttempt == 0) {
        _remoteReconnectAttempt = 1;
        unawaited(_recoverRemoteTask(token: token));
      } else {
        _scheduleRemoteReconnect(token);
      }
    }

    _streamSub = TavernApiClient.instance.subscribeTaskSse(taskId).listen(
      (frame) {
        if (receivedTerminalEvent || !_current(token)) return;
        _remoteReconnectAttempt = 0;
        final idx = state.messages.indexWhere((m) => m.id == messageId);
        if (idx == -1) return;

        if (frame.event == 'chunk' || frame.event == 'snapshot') {
          final fullContent = (frame.data['content'] ?? '').toString();
          _pendingStreamContent = fullContent;
          _pendingStreamMessageId = messageId;
          _pendingStreamBranchIndex = branchIndex;
          _scheduleStreamPace(token);
        } else if (frame.event == 'done') {
          receivedTerminalEvent = true;
          _streamSub = null;
          _applyRemoteTaskDone(
            token: token,
            messageId: messageId,
            branchIndex: branchIndex,
            data: frame.data,
            onCompleted: onCompleted,
          );
        } else if (frame.event == 'error') {
          receivedTerminalEvent = true;
          _streamSub = null;
          final errText = (frame.data['message'] ?? '生成异常').toString();
          _applyRemoteTaskError(
            token: token,
            messageId: messageId,
            branchIndex: branchIndex,
            errorText: errText,
          );
        }
      },
      onError: (_) => handleUnexpectedDisconnect(),
      onDone: handleUnexpectedDisconnect,
    );
  }

  void _applyRemoteTaskDone({
    required int token,
    required String messageId,
    required int branchIndex,
    required Map<String, dynamic> data,
    VoidCallback? onCompleted,
  }) {
    if (!_current(token)) return;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    final fallbackBranch = (idx != -1 && branchIndex < state.messages[idx].branches.length)
        ? state.messages[idx].branches[branchIndex]
        : '';
    final finalContent = (data['content'] ??
            _pendingStreamContent ??
            streamingPatchNotifier.value?.content ??
            fallbackBranch)
        .toString();
    final statusObj = _parseStatus(data['statusData']);
    final stateDiffs = _parseStoryStateDiff(data['storyStateDiff']);
    final inlineImgPrompt = (data['inlineImagePrompt'] ?? '').toString();
    final cleanReport = _parsePluginCleanReport(data['pluginCleanReport']);
    final updated = _mergeBufferedStreamIntoMessages(
      messageId: messageId,
      branchIndex: branchIndex,
      overrideContent: finalContent,
      statusData: statusObj,
      storyStateDiff: stateDiffs,
      inlineImagePrompt: inlineImgPrompt,
      pluginCleanReport: cleanReport,
      markNotStreaming: true,
    );
    _cancelPendingStreamFlush();
    _clearRemoteStreamTracking();
    _lastSyncFingerprint = null;
    streamingPatchNotifier.value = null;

    final bill = data['billing'];
    final receipt = bill is Map ? BillingReceipt.fromMap(bill) : null;
    final realTokens = receipt?.resolvedTotalTokens;
    final estimatedTokens = state.contextTokensUsed +
        (finalContent.length * 0.6).round().clamp(16, 4000);
    final nextContextTokens =
        (realTokens != null && realTokens > 0) ? realTokens : estimatedTokens;
    final completedCleanly = data['aborted'] != true;

    state = state.copyWith(
      lastBilling: receipt?.formatSummary() ?? state.lastBilling,
      lastBillingReceipt: receipt,
      messages: updated,
      isGenerating: false,
      clearActiveTask: true,
      clearStreamError: true,
      contextTokensUsed: nextContextTokens,
      completedAssistantNonce: completedCleanly
          ? state.completedAssistantNonce + 1
          : state.completedAssistantNonce,
      lastCompletedAssistantMessageId: completedCleanly
          ? messageId
          : state.lastCompletedAssistantMessageId,
    );
    if (receipt?.balanceAfter != null) {
      onBalanceChanged?.call();
    }
    if (onCompleted != null && data['aborted'] != true) {
      scheduleMicrotask(() {
        if (_current(token) && !state.isGenerating) onCompleted();
      });
    }
  }

  void _applyRemoteTaskError({
    required int token,
    required String messageId,
    required int branchIndex,
    required String errorText,
  }) {
    if (!_current(token)) return;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    final existingBuffered =
        _pendingStreamContent ?? streamingPatchNotifier.value?.content ?? '';
    final existingStored = (idx != -1 && branchIndex < state.messages[idx].branches.length)
        ? state.messages[idx].branches[branchIndex]
        : '';
    final resolvedText = existingBuffered.isNotEmpty
        ? existingBuffered
        : (existingStored.isNotEmpty ? existingStored : errorText);
    final updated = _mergeBufferedStreamIntoMessages(
      messageId: messageId,
      branchIndex: branchIndex,
      overrideContent: resolvedText,
      markNotStreaming: true,
    );
    _cancelPendingStreamFlush();
    _clearRemoteStreamTracking();
    _lastSyncFingerprint = null;
    streamingPatchNotifier.value = null;
    state = state.copyWith(
      messages: updated,
      isGenerating: false,
      clearActiveTask: true,
      streamError: errorText,
      retry: _regenerateRetry,
    );
  }

  void _failRemoteDisconnect({
    required int token,
    required String taskId,
    required String messageId,
    required int branchIndex,
    VoidCallback? onCompleted,
  }) {
    if (!_current(token) || !state.isGenerating) return;
    final updated = _mergeBufferedStreamIntoMessages(
      messageId: messageId,
      branchIndex: branchIndex,
      markNotStreaming: true,
    );
    _cancelPendingStreamFlush();
    _clearRemoteStreamTracking();
    streamingPatchNotifier.value = null;
    state = state.copyWith(
      messages: updated,
      isGenerating: false,
      clearActiveTask: true,
      streamError: '网络连接中断，后台仍在继续生成；恢复网络后可一键同步最新回复。',
      retry: (
        label: '继续同步',
        run: () => _resumeInterruptedRemoteTask(
          taskId: taskId,
          messageId: messageId,
          branchIndex: branchIndex,
          onCompleted: onCompleted,
        ),
      ),
    );
  }

  void _scheduleRemoteReconnect(int token) {
    if (!_current(token) || !state.isGenerating || _isAppBackgrounded) return;
    if (_remoteReconnectTimer != null || _recoveringRemoteStream) return;
    final taskId = _remoteStreamTaskId ?? state.activeTaskId;
    final messageId = _remoteStreamMessageId;
    if (taskId == null || taskId.isEmpty || messageId == null) return;

    final retryIndex = _remoteReconnectAttempt > 0
        ? _remoteReconnectAttempt - 1
        : 0;
    if (retryIndex >= _remoteReconnectDelays.length) {
      _failRemoteDisconnect(
        token: token,
        taskId: taskId,
        messageId: messageId,
        branchIndex: _remoteStreamBranchIndex,
        onCompleted: _remoteStreamOnCompleted,
      );
      return;
    }

    final delay = _remoteReconnectDelays[retryIndex];
    _remoteReconnectAttempt = retryIndex + 2;
    _remoteReconnectTimer = Timer(delay, () {
      _remoteReconnectTimer = null;
      if (!_current(token) || !state.isGenerating || _isAppBackgrounded) return;
      unawaited(_recoverRemoteTask(token: token));
    });
  }

  Future<void> _resumeInterruptedRemoteTask({
    required String taskId,
    required String messageId,
    required int branchIndex,
    VoidCallback? onCompleted,
  }) async {
    if (!mounted || state.isGenerating) return;
    final token = ++_generationEpoch;
    _remoteStreamTaskId = taskId;
    _remoteStreamMessageId = messageId;
    _remoteStreamBranchIndex = branchIndex;
    _remoteStreamOnCompleted = onCompleted;
    _remoteReconnectAttempt = 0;
    final updated = state.messages.map((m) {
      if (m.id == messageId) return m.copyWith(isStreaming: true);
      return m;
    }).toList();
    state = state.copyWith(
      messages: updated,
      isGenerating: true,
      activeTaskId: taskId,
      clearStreamError: true,
    );
    await _recoverRemoteTask(token: token);
  }

  Future<void> _recoverRemoteTask({required int token}) async {
    if (!_current(token) || !state.isGenerating || _recoveringRemoteStream) {
      return;
    }
    final taskId = _remoteStreamTaskId ?? state.activeTaskId;
    final messageId = _remoteStreamMessageId;
    final branchIndex = _remoteStreamBranchIndex;
    final onCompleted = _remoteStreamOnCompleted;
    if (taskId == null ||
        taskId.isEmpty ||
        messageId == null ||
        !TavernApiClient.instance.hasToken) {
      return;
    }

    _recoveringRemoteStream = true;
    _remoteReconnectTimer?.cancel();
    _remoteReconnectTimer = null;
    await _streamSub?.cancel();
    _streamSub = null;

    try {
      final status = await TavernApiClient.instance.getTaskStatus(taskId);
      if (!_current(token) || !state.isGenerating) return;

      final finished = status['finished'] == true;
      final errText = status['error']?.toString();
      if (finished) {
        if (errText != null && errText.isNotEmpty) {
          _applyRemoteTaskError(
            token: token,
            messageId: messageId,
            branchIndex: branchIndex,
            errorText: errText,
          );
        } else {
          _applyRemoteTaskDone(
            token: token,
            messageId: messageId,
            branchIndex: branchIndex,
            data: status,
            onCompleted: onCompleted,
          );
        }
        return;
      }

      // 仍在后台流式生成：先应用最新快照内容，再无缝接回 SSE 实时流
      final snapshotContent = (status['content'] ?? '').toString();
      if (snapshotContent.isNotEmpty) {
        _pendingStreamContent = snapshotContent;
        _pendingStreamMessageId = messageId;
        _pendingStreamBranchIndex = branchIndex;
        _scheduleStreamPace(token);
      }
      _openRemoteSseSubscription(
        token: token,
        taskId: taskId,
        messageId: messageId,
        branchIndex: branchIndex,
        onCompleted: onCompleted,
      );
    } on ApiException catch (e) {
      if (!_current(token) || !state.isGenerating) return;
      if (e.statusCode == 404) {
        // 后台任务已完成并超过内存缓存期，直接从数据库拉取已持久化的完整对话
        _cancelPendingStreamFlush();
        _clearRemoteStreamTracking();
        streamingPatchNotifier.value = null;
        state = state.copyWith(
          isGenerating: false,
          clearActiveTask: true,
          clearStreamError: true,
        );
        await _loadRemoteSession(silent: true, bypassThrottle: true, force: true);
        return;
      }
      final nonRetryableClientErr = e.statusCode != null &&
          e.statusCode! >= 400 &&
          e.statusCode! < 500 &&
          e.statusCode != 408 &&
          e.statusCode != 429;
      if (nonRetryableClientErr) {
        _failRemoteDisconnect(
          token: token,
          taskId: taskId,
          messageId: messageId,
          branchIndex: branchIndex,
          onCompleted: onCompleted,
        );
        return;
      }
      if (!_isAppBackgrounded) {
        _recoveringRemoteStream = false;
        _scheduleRemoteReconnect(token);
        return;
      }
    } on FormatException {
      if (!_current(token) || !state.isGenerating) return;
      _failRemoteDisconnect(
        token: token,
        taskId: taskId,
        messageId: messageId,
        branchIndex: branchIndex,
        onCompleted: onCompleted,
      );
      return;
    } catch (_) {
      if (!_current(token) || !state.isGenerating) return;
      if (!_isAppBackgrounded) {
        _recoveringRemoteStream = false;
        _scheduleRemoteReconnect(token);
        return;
      }
    } finally {
      _recoveringRemoteStream = false;
    }
  }

  void _regenerateOffline(ChatMessage last) {
    final newBranches = [...last.branches, ''];
    final newIndex = newBranches.length - 1;
    final updatedLast = last.copyWith(
      branches: newBranches,
      activeBranchIndex: newIndex,
      isStreaming: true,
    );
    final updatedList = [...state.messages]
      ..[state.messages.length - 1] = updatedLast;
    state = state.copyWith(
      messages: updatedList,
      isGenerating: true,
      clearStreamError: true,
    );
    if (_subscriptions.state.isActive) {
      _startLocalSubscriptionStream(
        chatId: null,
        messageId: last.id,
        branchIndex: newIndex,
        promptMessages: _buildOfflineLocalPromptMessages(
          state.messages.sublist(0, state.messages.length - 1),
        ),
      );
      return;
    }
    _startMockStreamingInto(
      messageId: last.id,
      branchIndex: newIndex,
      userPrompt: 'regenerate',
    );
  }

  Future<void> swipeBranch(String messageId, int delta) async {
    if (!mounted || state.isGenerating) return;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;

    final msg = state.messages[idx];
    if (msg.branchCount <= 1) return;

    final previousIndex = msg.activeBranchIndex;
    final targetIndex =
        (previousIndex + delta).clamp(0, msg.branchCount - 1);
    if (targetIndex == previousIndex) return;

    await _applyBranchIndex(
      messageId: messageId,
      previousIndex: previousIndex,
      targetIndex: targetIndex,
    );
  }

  Future<void> _applyBranchIndex({
    required String messageId,
    required int previousIndex,
    required int targetIndex,
  }) async {
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;
    final msg = state.messages[idx];
    final clamped = targetIndex.clamp(0, msg.branchCount - 1);

    final updatedList = [...state.messages]
      ..[idx] = msg.copyWith(activeBranchIndex: clamped);
    _cancelPendingStreamFlush();
    streamingPatchNotifier.value = null;
    state = state.copyWith(messages: updatedList, clearStreamError: true);

    if (!TavernApiClient.instance.hasToken) return;
    await _enqueueMessageMutation(messageId, (version) async {
      // 若期间已有更新的分支切换排队，直接跳过陈旧中间请求，保证最终一致性与零乱序
      if (!_isLatestMutation(messageId, version)) return;
      try {
        await TavernApiClient.instance.patchJson(
          '/api/messages/$messageId',
          {'activeBranchIndex': clamped},
        );
      } catch (_) {
        if (!_isLatestMutation(messageId, version)) return;
        final curIdx = state.messages.indexWhere((m) => m.id == messageId);
        if (curIdx != -1) {
          final curMsg = state.messages[curIdx];
          final rolledBack = [...state.messages]
            ..[curIdx] = curMsg.copyWith(
              activeBranchIndex: previousIndex.clamp(0, curMsg.branchCount - 1),
            );
          state = state.copyWith(
            messages: rolledBack,
            streamError: '分支切换同步云端失败，已自动回滚到原分支。',
            retry: (
              label: '重试切分支',
              run: () => _applyBranchIndex(
                    messageId: messageId,
                    previousIndex: previousIndex,
                    targetIndex: clamped,
                  ),
            ),
          );
        }
      }
    });
  }

  void stopGeneration() {
    if (!mounted) return;
    final epoch = ++_generationEpoch;
    final activeTaskToAbort = _remoteStreamTaskId ?? state.activeTaskId;
    final activeStreamingMsgId = _remoteStreamMessageId ??
        _localStreamMessageId ??
        state.messages.cast<ChatMessage?>().lastWhere(
              (m) => m?.isStreaming == true,
              orElse: () => null,
            )?.id;
    _clearRemoteStreamTracking();
    if (!state.isGenerating) return;
    _streamSub?.cancel();
    _streamSub = null;
    final wasLocal = _isLocalStreaming;
    final localChatId = _localStreamChatId;
    final localMsgId = _localStreamMessageId;
    final localBranchIdx = _localStreamBranchIndex;
    final localPartial = stripPartialLocalStatusForDisplay(_localRawBuffer);
    _isLocalStreaming = false;
    _localStreamChatId = null;
    _localStreamMessageId = null;
    _localRawBuffer = '';
    if (wasLocal) {
      _subscriptions.abortActiveStream();
    }

    var updatedList = _mergeBufferedStreamIntoMessages(markNotStreaming: true);
    if (activeStreamingMsgId != null) {
      updatedList = updatedList.map((m) {
        if (m.id != activeStreamingMsgId || m.role != MessageRole.assistant) {
          return m;
        }
        final bIdx = m.activeBranchIndex.clamp(0, m.branches.length - 1);
        if (m.branches[bIdx].trim().isEmpty) {
          final nextBranches = [...m.branches];
          nextBranches[bIdx] = '（已中断生成）';
          return m.copyWith(branches: nextBranches, isStreaming: false);
        }
        return m;
      }).toList();
    }
    _cancelPendingStreamFlush();
    streamingPatchNotifier.value = null;
    _lastSyncFingerprint = null;

    if (wasLocal &&
        localChatId != null &&
        localMsgId != null &&
        TavernApiClient.instance.hasToken) {
      unawaited(
        _enqueueMessageMutation(localMsgId, (version) async {
          if (!_isLatestMutation(localMsgId, version)) return;
          try {
            await TavernApiClient.instance.postJson(
              '/api/chats/$localChatId/messages/$localMsgId/commit-local',
              {
                'branchIndex': localBranchIdx,
                'rawContent': localPartial,
                'status': 'aborted',
              },
            );
            _lastSyncFingerprint = null;
          } on ApiException catch (e) {
            if (e.statusCode == 404) return;
            if (_current(epoch)) state = state.copyWith(streamError: _syncError);
          } catch (_) {
            if (_current(epoch)) state = state.copyWith(streamError: _syncError);
          }
        }),
      );
    }
    unawaited(_abortTask(activeTaskToAbort));

    state = state.copyWith(
      messages: updatedList,
      isGenerating: false,
      clearActiveTask: true,
      clearStreamError: true,
    );
  }

  void clearStreamError() {
    if (state.streamError == null) return;
    state = state.copyWith(clearStreamError: true);
  }

  Future<bool> editMessage(String messageId, String newContent) async {
    if (!mounted || state.isGenerating) return false;
    final trimmed = newContent.trim();
    if (trimmed.isEmpty) return false;

    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return false;

    final msg = state.messages[idx];
    final activeIdx = msg.activeBranchIndex;
    final previousBranches = [...msg.branches];
    final nextBranches = [...msg.branches];
    nextBranches[activeIdx] = trimmed;

    final updatedList = [...state.messages]
      ..[idx] = msg.copyWith(branches: nextBranches);
    state = state.copyWith(messages: updatedList, clearStreamError: true);

    if (!TavernApiClient.instance.hasToken) return true;
    var ok = true;
    await _enqueueMessageMutation(messageId, (version) async {
      if (!_isLatestMutation(messageId, version)) return;
      try {
        await TavernApiClient.instance.patchJson(
          '/api/messages/$messageId',
          {'content': trimmed, 'activeBranchIndex': activeIdx},
        );
        _lastSyncFingerprint = null;
      } catch (_) {
        ok = false;
        if (!_isLatestMutation(messageId, version)) return;
        final curIdx = state.messages.indexWhere((m) => m.id == messageId);
        if (curIdx != -1) {
          final curMsg = state.messages[curIdx];
          final rolledBack = [...state.messages]
            ..[curIdx] = curMsg.copyWith(branches: previousBranches);
          state = state.copyWith(
            messages: rolledBack,
            streamError: '消息编辑保存失败，已自动恢复原内容。',
            retry: (
              label: '重试保存编辑',
              run: () async {
                await editMessage(messageId, trimmed);
              },
            ),
          );
        }
      }
    });
    return ok;
  }

  bool _isContinuingStory = false;

  static final RegExp _trailingMetaBlockRe = RegExp(
    r'(?:\s*(?:<(moyu_choices|options|choices|status|status_bar|state)\b[^>]*>[\s\S]*?</\1>))+\s*$',
    caseSensitive: false,
  );

  static ({String body, String trailingMeta}) _splitTrailingMetaBlocks(
    String raw,
  ) {
    final m = _trailingMetaBlockRe.firstMatch(raw);
    if (m == null) {
      return (body: raw.trimRight(), trailingMeta: '');
    }
    final body = raw.substring(0, m.start).trimRight();
    final trailing = m.group(0)?.trim() ?? '';
    if (body.isEmpty) {
      return (body: raw.trimRight(), trailingMeta: '');
    }
    return (body: body, trailingMeta: trailing);
  }

  static String _dedupeContinuationPrefix(
    String original,
    String continuation,
  ) {
    final orig = original.trimRight();
    var cont = continuation.trimLeft();
    if (orig.isEmpty || cont.isEmpty) return cont;
    final tail = orig.length > 80 ? orig.substring(orig.length - 80) : orig;
    final maxOverlap = math.min(tail.length, cont.length);
    for (var overlap = maxOverlap; overlap >= 4; overlap--) {
      if (tail.endsWith(cont.substring(0, overlap))) {
        cont = cont.substring(overlap).trimLeft();
        break;
      }
    }
    return cont;
  }

  Future<String> _generateLocalSubscriptionContinuation({
    required String charName,
    required String bodyClean,
    required String recentContext,
    required String directionHint,
  }) async {
    final tailExcerpt = bodyClean.length > 2400
        ? bodyClean.substring(bodyClean.length - 2400)
        : bodyClean;
    final promptMessages = <Map<String, String>>[
      {
        'role': 'system',
        'content':
            '你是顶级中文剧情小说续写助手。请严格紧贴角色「$charName」上一段未完或刚落笔的正文末尾继续往下续写。\n'
            '硬性规则：\n'
            '1. 严禁重复或改写原段已有句子，直接从最后一个字/标点之后自然接续。\n'
            '2. 保持与原段完全一致的人称、文风、语气与人物性格。\n'
            '3. 只输出纯续写正文（约 120～260 字），不要输出 <details>/<think>/<status>/<moyu_choices> 等元标签或标题说明。',
      },
      {
        'role': 'user',
        'content': [
          if (recentContext.trim().isNotEmpty) '【前情提要】\n$recentContext',
          '【需要紧贴末尾续写的原段正文】\n$tailExcerpt',
          if (directionHint.trim().isNotEmpty) '【玩家指定续写方向】\n${directionHint.trim()}',
          '请直接输出紧接原段末尾的续写正文：',
        ].join('\n\n'),
      },
    ];
    final buf = StringBuffer();
    await for (final event in _subscriptions.streamCompletion(promptMessages)) {
      if (!mounted) break;
      final delta = event.textDelta ?? '';
      if (delta.isNotEmpty) buf.write(delta);
      if (event.done) break;
    }
    final cleaned = sanitizeSceneTextForImagePrompt(
      buf.toString(),
      maxChars: 2400,
    );
    return _dedupeContinuationPrefix(bodyClean, cleaned);
  }

  /// 剧情无缝续写（SillyTavern Continue 增强版）：紧贴指定 AI 回复末尾续写并保存，保留原文并支持一键撤销
  Future<({bool ok, String? previousContent, String? continuation})>
      continueAssistantMessage(
    String messageId, {
    String directionHint = '',
  }) async {
    if (!mounted || state.isGenerating || _isContinuingStory) {
      return (ok: false, previousContent: null, continuation: null);
    }
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) {
      return (ok: false, previousContent: null, continuation: null);
    }
    final msg = state.messages[idx];
    if (msg.role != MessageRole.assistant || msg.isStreaming || msg.isVoice) {
      return (ok: false, previousContent: null, continuation: null);
    }
    final original = msg.content.trim();
    if (original.isEmpty) {
      return (ok: false, previousContent: null, continuation: null);
    }

    final split = _splitTrailingMetaBlocks(original);
    final bodyCore = split.body;
    final trailingMeta = split.trailingMeta;
    final cleanBodyForLlm =
        sanitizeSceneTextForImagePrompt(bodyCore, maxChars: 2400);
    final llmMessageContent =
        cleanBodyForLlm.isNotEmpty ? cleanBodyForLlm : bodyCore;

    _isContinuingStory = true;
    state = state.copyWith(isGenerating: true, clearStreamError: true);
    try {
      final charName = characterName;
      final recentLines = <String>[];
      final start = math.max(0, idx - 4);
      for (var i = start; i < idx; i++) {
        final m = state.messages[i];
        final rawC = m.content.trim();
        if (rawC.isEmpty) continue;
        final cleanedC = sanitizeSceneTextForImagePrompt(rawC, maxChars: 280);
        final c = cleanedC.isNotEmpty ? cleanedC : rawC;
        final who = m.role == MessageRole.assistant ? charName : '玩家';
        recentLines.add('$who: ${c.length > 260 ? c.substring(0, 260) : c}');
      }
      final recentJoined = recentLines.join('\n');

      String rawCont;
      if (_subscriptions.state.isActive) {
        rawCont = await _generateLocalSubscriptionContinuation(
          charName: charName,
          bodyClean: llmMessageContent,
          recentContext: recentJoined,
          directionHint: directionHint,
        );
      } else {
        final res = await TavernPlayExtrasApi.instance.fetchContinueStory(
          characterId: state.characterId,
          characterName: charName,
          messageContent: llmMessageContent,
          recentContext: recentJoined,
          directionHint: directionHint,
        );
        rawCont = sanitizeSceneTextForImagePrompt(
          res.continuation,
          maxChars: 2400,
        );
      }

      if (!mounted) {
        return (ok: false, previousContent: null, continuation: null);
      }
      final cont = _dedupeContinuationPrefix(llmMessageContent, rawCont).trim();
      if (cont.isEmpty) {
        state = state.copyWith(isGenerating: false);
        return (ok: false, previousContent: null, continuation: null);
      }
      final endsSentence = RegExp(r'[。！？…\.\!\?」』”"]$').hasMatch(bodyCore);
      final stitchedBody =
          endsSentence ? '$bodyCore\n\n$cont' : '$bodyCore$cont';
      final merged = trailingMeta.isNotEmpty
          ? '$stitchedBody\n\n$trailingMeta'
          : stitchedBody;
      state = state.copyWith(isGenerating: false);
      final saved = await editMessage(messageId, merged);
      return (
        ok: saved,
        previousContent: original,
        continuation: cont,
      );
    } catch (_) {
      if (mounted) {
        state = state.copyWith(
          isGenerating: false,
          streamError: '剧情续写暂时未响应，请稍后再试。',
        );
      }
      return (ok: false, previousContent: null, continuation: null);
    } finally {
      _isContinuingStory = false;
      if (mounted && state.isGenerating) {
        state = state.copyWith(isGenerating: false);
      }
    }
  }

  /// 一键切换指定消息的「去八股净化版」与「保留原稿」（支持云端持久写回与本地预览回退）
  Future<bool> toggleMessageCleanDraft(
    String messageId, {
    required bool restore,
  }) async {
    if (!mounted) return false;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return false;
    final msg = state.messages[idx];
    final report = msg.pluginCleanReport;
    if (report == null || !report.hasDraft) return false;

    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/chats/$chatId/messages/$messageId/toggle-clean-draft',
          <String, dynamic>{'restore': restore},
        );
        if (!mounted) return false;
        final nextContent = (res['content'] ?? '').toString();
        final nextReport = _parsePluginCleanReport(res['pluginCleanReport']) ??
            report.copyWith(restored: restore);
        final updated = state.messages.map((m) {
          if (m.id != messageId) return m;
          final branches = [...m.branches];
          final bIdx = m.activeBranchIndex.clamp(0, branches.length - 1);
          if (nextContent.isNotEmpty) {
            branches[bIdx] = nextContent;
          }
          return m.copyWith(
            branches: branches,
            pluginCleanReport: nextReport,
          );
        }).toList();
        state = state.copyWith(messages: updated);
        return true;
      } catch (_) {
        return false;
      }
    }

    final localNext = restore ? report.originalText : report.cleanedText;
    if (localNext.isEmpty) return false;
    final updated = state.messages.map((m) {
      if (m.id != messageId) return m;
      final branches = [...m.branches];
      final bIdx = m.activeBranchIndex.clamp(0, branches.length - 1);
      branches[bIdx] = localNext;
      return m.copyWith(
        branches: branches,
        pluginCleanReport: report.copyWith(restored: restore),
      );
    }).toList();
    state = state.copyWith(messages: updated);
    return true;
  }

  /// 同一张角色卡开启全新聊天：默认将当前对话自动归档到世界线树（随时可切回），并从开场白干净重开
  Future<bool> startNewChat({
    String title = '',
    bool archiveCurrent = true,
    int openingBranchIndex = 0,
  }) async {
    if (!mounted || state.isGenerating) return false;
    stopGeneration();

    if (_requiresRemote &&
        TavernApiClient.instance.hasToken &&
        (state.remoteChatId == null || state.remoteChatId!.isEmpty)) {
      await _loadRemoteSession();
      if (!mounted) return false;
    }

    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/chats/$chatId/new-chat',
          <String, dynamic>{
            'title': title.trim(),
            'archiveCurrent': archiveCurrent,
            'openingBranchIndex': openingBranchIndex,
          },
        );
        if (!mounted) return false;
        final rawMsgs = res['messages'];
        if (rawMsgs is! List) return false;
        final parsed = rawMsgs
            .whereType<Map>()
            .map((e) => _parseServerMessage(Map<String, dynamic>.from(e)))
            .toList();
        String? activeWlName;
        final rawWls = res['worldlines'];
        if (rawWls is List) {
          for (final item in rawWls.whereType<Map>()) {
            if (item['isActive'] == true) {
              activeWlName = item['name']?.toString();
              break;
            }
          }
        }
        streamingPatchNotifier.value = null;
        state = state.copyWith(
          messages: parsed,
          activeWorldlineName: activeWlName ??
              (title.trim().isNotEmpty ? title.trim() : '新聊天'),
          contextTokensUsed:
              (res['contextTokensUsed'] as num?)?.toInt() ?? 420,
          hasMoreHistory: false,
          isLoadingMore: false,
          oldestSeq: 0,
          totalMessages: parsed.length,
          isGenerating: false,
          clearActiveTask: true,
          clearStreamError: true,
        );
        return true;
      } catch (_) {
        if (mounted) {
          state = state.copyWith(
            streamError: '开启新聊天失败，请检查网络连接后重试。',
          );
        }
        return false;
      }
    }

    // 离线 / 游客模式降级：先归档当前记录到本地存档，再生成干净开场白
    if (archiveCurrent && state.messages.length > 1) {
      final cpId = 'cp_${DateTime.now().microsecondsSinceEpoch}';
      final preview = state.messages.last.content.trim();
      _localCheckpoints.insert(
        0,
        _LocalCheckpointEntry(
          ChatCheckpointSummary(
            id: cpId,
            title: '旧对话自动归档 #${_localCheckpoints.length + 1}',
            note: '开启新聊天时自动保存',
            messageCount: state.messages.length,
            previewText:
                preview.length > 80 ? '${preview.substring(0, 80)}…' : preview,
            createdAt: DateTime.now().toIso8601String(),
          ),
          List<ChatMessage>.from(state.messages),
        ),
      );
    }

    final freshMessages = _buildInitialOpeningMessages(
      openingMessage: openingMessage,
      alternateGreetings: alternateGreetings,
      characterName: characterName,
      userName: userName,
      enableStatusBar: enableStatusBar,
      initialLocation: initialLocation,
      initialAffinity: initialAffinity,
      id: 'msg_opening_${DateTime.now().microsecondsSinceEpoch}',
      activeBranchIndex: openingBranchIndex,
    );

    streamingPatchNotifier.value = null;
    state = state.copyWith(
      messages: freshMessages,
      activeWorldlineName: title.trim().isNotEmpty ? title.trim() : '新聊天',
      contextTokensUsed: freshMessages.isEmpty ? 0 : 420,
      hasMoreHistory: false,
      isLoadingMore: false,
      oldestSeq: 0,
      totalMessages: freshMessages.length,
      isGenerating: false,
      clearActiveTask: true,
      clearStreamError: true,
    );
    return true;
  }

  /// 从云端拉取当前角色会话的全部无截断剧情消息（绕过聊天页分页加载窗口，支持任意世界线或 'all' 合集）。
  Future<ChatFullExportPayload> fetchAllMessagesForExport({
    String? worldlineId,
  }) async {
    if (_requiresRemote &&
        TavernApiClient.instance.hasToken &&
        (state.remoteChatId == null || state.remoteChatId!.isEmpty)) {
      await _loadRemoteSession();
    }
    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return ChatFullExportPayload(
        characterName: characterName,
        playerName: userName,
        activeWorldlineId: 'main',
        selectedWorldlineId: 'main',
        selectedWorldlineName: state.activeWorldlineName,
        totalMessages: state.messages.length,
        messages: state.messages,
        volumes: <NovelExportVolume>[
          NovelExportVolume(
            id: 'main',
            name: state.activeWorldlineName,
            isActive: true,
            messages: state.messages,
          ),
        ],
      );
    }

    final cleanWl = (worldlineId ?? '').trim();
    final query = cleanWl.isNotEmpty
        ? '?worldlineId=${Uri.encodeQueryComponent(cleanWl)}'
        : '';
    final res = await TavernApiClient.instance.getJson(
      '/api/chats/$chatId/export-full$query',
    );

    final rawMsgs = res['messages'];
    final parsedMessages = rawMsgs is List
        ? rawMsgs
            .whereType<Map>()
            .map((e) => _parseServerMessage(Map<String, dynamic>.from(e)))
            .toList()
        : state.messages;

    final rawWls = res['worldlines'];
    final parsedWls = rawWls is List
        ? rawWls
            .whereType<Map>()
            .map((e) => WorldlineNodeModel.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <WorldlineNodeModel>[];

    final rawVols = res['volumes'];
    final parsedVols = <NovelExportVolume>[];
    if (rawVols is List) {
      for (final item in rawVols.whereType<Map>()) {
        final map = Map<String, dynamic>.from(item);
        final vMsgs = map['messages'] is List
            ? (map['messages'] as List)
                .whereType<Map>()
                .map((m) => _parseServerMessage(Map<String, dynamic>.from(m)))
                .toList()
            : const <ChatMessage>[];
        parsedVols.add(
          NovelExportVolume(
            id: (map['id'] ?? '').toString(),
            name: (map['name'] ?? '当前主线').toString(),
            tag: (map['tag'] ?? '').toString(),
            isActive: map['isActive'] == true,
            messages: vMsgs,
          ),
        );
      }
    }

    return ChatFullExportPayload(
      characterName: (res['characterName'] ?? characterName).toString(),
      playerName: (res['playerName'] ?? userName).toString(),
      activeWorldlineId: (res['activeWorldlineId'] ?? 'main').toString(),
      selectedWorldlineId: (res['selectedWorldlineId'] ?? 'main').toString(),
      selectedWorldlineName:
          (res['selectedWorldlineName'] ?? state.activeWorldlineName).toString(),
      totalMessages:
          (res['totalMessages'] as num?)?.toInt() ?? parsedMessages.length,
      messages: parsedMessages,
      volumes: parsedVols,
      worldlines: parsedWls,
    );
  }

  /// 导入 SillyTavern `.jsonl` / JSON 聊天记录（支持新建世界线 / 追加 / 自动备份替换三种安全模式）
  Future<({bool ok, int importedCount, int swipeCount, String message})>
      importChatJsonl({
    required String content,
    String mode = 'new_worldline',
    String worldlineName = '',
    String filename = '',
  }) async {
    if (!mounted) {
      return (ok: false, importedCount: 0, swipeCount: 0, message: '会话已关闭');
    }
    if (state.isGenerating) {
      return (
        ok: false,
        importedCount: 0,
        swipeCount: 0,
        message: '请先等待或停止当前生成后再导入记录'
      );
    }

    if (_requiresRemote &&
        TavernApiClient.instance.hasToken &&
        (state.remoteChatId == null || state.remoteChatId!.isEmpty)) {
      await _loadRemoteSession();
      if (!mounted) {
        return (ok: false, importedCount: 0, swipeCount: 0, message: '会话已关闭');
      }
    }

    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return (
        ok: false,
        importedCount: 0,
        swipeCount: 0,
        message: '请先登录酒馆账号后再导入云端聊天存档'
      );
    }

    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/import-jsonl',
        <String, dynamic>{
          'content': content,
          'mode': mode,
          'worldlineName': worldlineName.trim(),
          'filename': filename.trim(),
        },
      );
      if (!mounted) {
        return (ok: false, importedCount: 0, swipeCount: 0, message: '会话已关闭');
      }
      final rawMsgs = res['messages'];
      if (rawMsgs is! List) {
        return (ok: false, importedCount: 0, swipeCount: 0, message: '导入响应格式异常');
      }
      final parsed = rawMsgs
          .whereType<Map>()
          .map((e) => _parseServerMessage(Map<String, dynamic>.from(e)))
          .toList();
      String? activeWlName;
      final rawWls = res['worldlines'];
      if (rawWls is List) {
        for (final item in rawWls.whereType<Map>()) {
          if (item['isActive'] == true) {
            activeWlName = item['name']?.toString();
            break;
          }
        }
      }
      streamingPatchNotifier.value = null;
      state = state.copyWith(
        messages: parsed,
        activeWorldlineName: activeWlName ?? state.activeWorldlineName,
        contextTokensUsed:
            (res['contextTokensUsed'] as num?)?.toInt() ?? state.contextTokensUsed,
        hasMoreHistory: false,
        isLoadingMore: false,
        oldestSeq: 0,
        totalMessages: parsed.length,
        isGenerating: false,
        clearActiveTask: true,
        clearStreamError: true,
      );
      final importedCount = (res['importedCount'] as num?)?.toInt() ?? parsed.length;
      final swipeCount = (res['swipeCount'] as num?)?.toInt() ?? importedCount;
      return (
        ok: true,
        importedCount: importedCount,
        swipeCount: swipeCount,
        message: '已成功导入 $importedCount 幕对话（含 $swipeCount 个分支）'
      );
    } catch (e) {
      return (
        ok: false,
        importedCount: 0,
        swipeCount: 0,
        message: '导入聊天记录失败：$e'
      );
    }
  }

  Future<bool> deleteMessage(String messageId) async {
    if (!mounted || state.isGenerating) return false;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return false;
    final removedMsg = state.messages[idx];
    // 若删除的是用户消息，且紧随其后的下一条是空壳中断 AI 占位，前端与后端联动一并清理
    ChatMessage? pairedPlaceholder;
    if (removedMsg.role == MessageRole.user && idx + 1 < state.messages.length) {
      final candidate = state.messages[idx + 1];
      if (_isEmptyInterruptedAssistantMessage(candidate)) {
        pairedPlaceholder = candidate;
      }
    }
    final localRemoveIds = <String>{
      messageId,
      if (pairedPlaceholder != null) pairedPlaceholder.id,
    };
    if (_pendingLocalCommit != null &&
        localRemoveIds.contains(_pendingLocalCommit!.messageId)) {
      _pendingLocalCommit = null;
    }
    if (pairedPlaceholder != null) {
      // 递增关联空壳消息版本号，使尚未发出的 commit-local(aborted) 自动跳过
      _messageMutationVersions[pairedPlaceholder.id] =
          (_messageMutationVersions[pairedPlaceholder.id] ?? 0) + 1;
    }
    final updatedList =
        state.messages.where((m) => !localRemoveIds.contains(m.id)).toList();
    state = state.copyWith(messages: updatedList, clearStreamError: true);

    if (!TavernApiClient.instance.hasToken) return true;
    var ok = true;
    await _enqueueMessageMutation(messageId, (version) async {
      try {
        final res =
            await TavernApiClient.instance.deleteJson('/api/messages/$messageId');
        _lastSyncFingerprint = null;
        final serverDeleted = (res['deletedMessageIds'] as List?)
                ?.map((e) => e.toString())
                .toSet() ??
            <String>{messageId};
        if (mounted && serverDeleted.length > 1) {
          final stillPresent =
              state.messages.any((m) => serverDeleted.contains(m.id));
          if (stillPresent) {
            state = state.copyWith(
              messages: state.messages
                  .where((m) => !serverDeleted.contains(m.id))
                  .toList(),
            );
          }
        }
        // 兼容旧版服务端未返回联动清理时，补删紧随其后的空壳中断 AI 占位
        if (pairedPlaceholder != null &&
            !serverDeleted.contains(pairedPlaceholder.id)) {
          try {
            await TavernApiClient.instance
                .deleteJson('/api/messages/${pairedPlaceholder.id}');
          } on ApiException catch (e) {
            if (e.statusCode != 404) rethrow;
          }
        }
      } catch (_) {
        ok = false;
        if (!mounted) return;
        if (!state.messages.any((m) => m.id == messageId)) {
          final restored = [...state.messages];
          final insertAt = idx.clamp(0, restored.length);
          restored.insert(insertAt, removedMsg);
          if (pairedPlaceholder != null &&
              !restored.any((m) => m.id == pairedPlaceholder!.id)) {
            restored.insert(
              (insertAt + 1).clamp(0, restored.length),
              pairedPlaceholder,
            );
          }
          state = state.copyWith(
            messages: restored,
            streamError: '删除消息同步云端失败，已自动恢复该消息。',
            retry: (
              label: '重试删除',
              run: () async {
                await deleteMessage(messageId);
              },
            ),
          );
        }
      }
    });
    return ok;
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

  /// 调整当前会话的模型思考档位（跟随预设 / 关闭 / 极速 / 低 / 中 / 高 / 极高 + 可选思考预算 Token）
  Future<void> setThinkingEffort({
    required String thinkingMode,
    String reasoningEffort = '',
    int? thinkingBudget,
  }) async {
    final normMode = const {'follow', 'control', 'disable'}.contains(thinkingMode)
        ? thinkingMode
        : 'follow';
    final normEffort = normMode == 'disable'
        ? 'none'
        : (normMode == 'control'
            ? (const {'minimal', 'low', 'medium', 'high', 'xhigh'}
                    .contains(reasoningEffort)
                ? reasoningEffort
                : 'medium')
            : '');
    final nextBudget = thinkingBudget ??
        (normMode == 'disable'
            ? 0
            : (normMode == 'follow' ? -1 : state.thinkingBudget));
    final normBudget =
        normMode == 'disable' ? 0 : (nextBudget <= 0 ? -1 : nextBudget.clamp(256, 65536));

    state = state.copyWith(
      thinkingMode: normMode,
      reasoningEffort: normEffort,
      thinkingBudget: normBudget,
    );
    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      try {
        final res = await TavernApiClient.instance.patchJson(
          '/api/chats/${state.remoteChatId}/settings',
          {
            'thinkingMode': normMode,
            'reasoningEffort': normEffort,
            'thinkingBudget': normBudget,
          },
        );
        if (!mounted) return;
        state = state.copyWith(
          thinkingMode: (res['thinkingMode'] ?? normMode).toString(),
          reasoningEffort: (res['reasoningEffort'] ?? normEffort).toString(),
          thinkingBudget:
              (res['thinkingBudget'] as num?)?.toInt() ?? normBudget,
        );
      } catch (_) {}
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
        _cloudModel = res['activeModel']?.toString() ?? _cloudModel;
        _cloudWindow = (res['modelContextLimit'] as num?)?.toInt() ?? _cloudWindow;
        state = _withModel(state.copyWith(
          contextTokensLimit: (res['contextLimitTokens'] as num?)?.toInt() ?? nextLimit,
          autoContextLimit: res['autoContextLimit'] as bool? ?? isAuto,
        ));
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
      clearStreamError: true,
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
    final token = _generationEpoch;
    _streamSub?.cancel();
    _cancelPendingStreamFlush();
    streamingPatchNotifier.value = null;
    final result = chatRepository.streamReply(
      characterId: characterId,
      userInput: userPrompt,
      variantSeed: _variantCounter++,
    );

    final buffer = StringBuffer();
    _streamSub = result.stream.listen(
      (chunk) {
        if (!_current(token)) return;
        buffer.write(chunk);
        _pendingStreamContent = buffer.toString();
        _pendingStreamMessageId = messageId;
        _pendingStreamBranchIndex = branchIndex;
        _scheduleStreamPace(token);
      },
      onDone: () {
        if (!_current(token)) return;
        final finalText = buffer.toString();
        final updatedList = _mergeBufferedStreamIntoMessages(
          messageId: messageId,
          branchIndex: branchIndex,
          overrideContent: finalText,
          statusData: enableStatusBar ? result.finalStatus : null,
          markNotStreaming: true,
        );
        _cancelPendingStreamFlush();
        streamingPatchNotifier.value = null;
        state = state.copyWith(
          messages: updatedList,
          isGenerating: false,
          contextTokensUsed: state.contextTokensUsed +
              (finalText.length * 0.6).round().clamp(16, 4000),
        );
      },
      onError: (_) {
        if (!_current(token)) return;
        stopGeneration();
      },
    );
  }

  final List<_LocalCheckpointEntry> _localCheckpoints = <_LocalCheckpointEntry>[];

  Future<List<ChatCheckpointSummary>> listCheckpoints() async {
    final chatId = await _ensureRemoteChatId();
    if (TavernApiClient.instance.hasToken && chatId != null && chatId.isNotEmpty) {
      final res =
          await TavernApiClient.instance.getJson('/api/chats/$chatId/checkpoints');
      final raw = res['checkpoints'];
      if (raw is List) {
        return raw
            .whereType<Map<String, dynamic>>()
            .map(ChatCheckpointSummary.fromJson)
            .toList();
      }
      return const <ChatCheckpointSummary>[];
    }
    if (_requiresRemote && TavernApiClient.instance.hasToken) {
      throw const ApiException('云端会话同步未就绪，请检查网络后重试');
    }
    return _localCheckpoints.map((e) => e.summary).toList();
  }

  Future<ChatCheckpointSummary> createCheckpoint({
    required String title,
    String note = '',
    String? upToMessageId,
  }) async {
    final cleanTitle = title.trim().isEmpty ? '剧情存档' : title.trim();
    final chatId = await _ensureRemoteChatId();
    if (TavernApiClient.instance.hasToken && chatId != null && chatId.isNotEmpty) {
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/checkpoints',
        {
          'title': cleanTitle,
          'note': note.trim(),
          if (upToMessageId != null && upToMessageId.isNotEmpty)
            'upToMessageId': upToMessageId,
        },
      );
      final raw = res['checkpoint'];
      if (raw is Map<String, dynamic>) {
        return ChatCheckpointSummary.fromJson(raw);
      }
      throw const ApiException('服务器未返回有效的存档信息');
    }
    if (_requiresRemote && TavernApiClient.instance.hasToken) {
      throw const ApiException('云端会话同步未就绪，存档暂未上传，请检查网络后重试');
    }

    var snap = List<ChatMessage>.from(state.messages);
    if (upToMessageId != null && upToMessageId.isNotEmpty) {
      final idx = snap.indexWhere((m) => m.id == upToMessageId);
      if (idx >= 0) {
        snap = snap.sublist(0, idx + 1);
      }
    }
    final summary = ChatCheckpointSummary(
      id: 'local_chk_${DateTime.now().millisecondsSinceEpoch}',
      title: cleanTitle,
      note: note.trim(),
      messageCount: snap.length,
      previewText: snap.isNotEmpty
          ? snap.last.content.replaceAll('\n', ' ').trim()
          : '',
      createdAt: DateTime.now().toIso8601String(),
    );
    _localCheckpoints.insert(0, _LocalCheckpointEntry(summary, snap));
    return summary;
  }

  Future<void> restoreCheckpoint(
    String checkpointId, {
    bool autoBackup = true,
  }) async {
    if (state.isGenerating) {
      stopGeneration();
    }
    final chatId = await _ensureRemoteChatId();
    if (TavernApiClient.instance.hasToken && chatId != null && chatId.isNotEmpty) {
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/checkpoints/$checkpointId/restore',
        {'autoBackup': autoBackup},
      );
      _lastSyncFingerprint = null;
      final rawMsgs = res['messages'];
      if (rawMsgs is List) {
        final parsed = rawMsgs
            .whereType<Map<String, dynamic>>()
            .map(_parseServerMessage)
            .toList();
        state = state.copyWith(
          messages: parsed,
          isGenerating: false,
          clearStreamError: true,
        );
      }
      return;
    }
    if (_requiresRemote && TavernApiClient.instance.hasToken) {
      throw const ApiException('云端会话同步未就绪，请检查网络后重试');
    }

    final idx = _localCheckpoints.indexWhere((e) => e.summary.id == checkpointId);
    if (idx < 0) return;
    final target = _localCheckpoints[idx];
    if (autoBackup && state.messages.isNotEmpty) {
      final bk = ChatCheckpointSummary(
        id: 'local_chk_bk_${DateTime.now().millisecondsSinceEpoch}',
        title: '读档前自动备份',
        note: '切回「${target.summary.title}」前自动留档',
        messageCount: state.messages.length,
        previewText: state.messages.last.content.replaceAll('\n', ' ').trim(),
        createdAt: DateTime.now().toIso8601String(),
      );
      _localCheckpoints.insert(
        0,
        _LocalCheckpointEntry(bk, List<ChatMessage>.from(state.messages)),
      );
    }
    state = state.copyWith(
      messages: List<ChatMessage>.from(target.messages),
      isGenerating: false,
      clearStreamError: true,
    );
  }

  Future<void> deleteCheckpoint(String checkpointId) async {
    final chatId = await _ensureRemoteChatId();
    if (TavernApiClient.instance.hasToken && chatId != null && chatId.isNotEmpty) {
      await TavernApiClient.instance
          .deleteJson('/api/chats/$chatId/checkpoints/$checkpointId');
      return;
    }
    _localCheckpoints.removeWhere((e) => e.summary.id == checkpointId);
  }

  /// 卡文灵感助手：拉取 3 条不同风格（温柔互动 / 推进剧情 / 整活反差）的玩家回复建议
  Future<List<ReplySuggestionItem>> fetchReplySuggestions() async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/chats/$chatId/suggestions',
          const <String, dynamic>{},
        );
        final raw = res['suggestions'];
        if (raw is List && raw.isNotEmpty) {
          return raw
              .whereType<Map>()
              .map((e) =>
                  ReplySuggestionItem.fromJson(Map<String, dynamic>.from(e)))
              .where((s) => s.text.trim().isNotEmpty)
              .toList();
        }
      } catch (_) {
        // 回退到本地高质量剧情灵感模板
      }
    }
    return <ReplySuggestionItem>[
      ReplySuggestionItem(
        style: '温柔互动',
        text: '*轻轻走近一步，放柔声音看向$characterName。* 「别急，先把心里的想法慢慢告诉我，我一直在听。」',
      ),
      ReplySuggestionItem(
        style: '推进剧情',
        text: '*压低嗓音，目光带着几分试探望向$characterName。* 「刚才那件事绝对没那么简单——接下来我们该去哪里找线索？」',
      ),
      ReplySuggestionItem(
        style: '整活反差',
        text: '*忽然弯起眼角，一本正经地打量起$characterName。* 「先说好，刚才那句话我可记小本本上了，打算怎么补偿我？」',
      ),
    ];
  }

  // ==========================================================================
  // 四合一剧情工坊能力：上下文编译器 / 剧情状态变量 / 世界线分支树 / 多角色群聊
  // ==========================================================================

  Future<CompiledPromptAst> compileContextAst({
    int? simulateLimitTokens,
    ContextCompilerConfig? previewConfig,
  }) async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/context-compiler/compile',
        <String, dynamic>{
          if (simulateLimitTokens != null)
            'simulateLimitTokens': simulateLimitTokens,
          if (previewConfig != null) 'previewConfig': previewConfig.toJson(),
        },
      );
      return CompiledPromptAst.fromJson(res);
    }
    // 离线预览模式
    final limit = simulateLimitTokens ?? state.contextTokensLimit;
    final used = state.contextTokensUsed;
    return CompiledPromptAst(
      targetLimitTokens: limit,
      usedTokens: used,
      excludedTokens: 0,
      droppedTokens: 0,
      utilization: limit > 0 ? (used / limit) : 0.0,
      categoryBreakdown: <String, int>{'character': 320, 'history': used},
      blocks: <CompiledPromptBlock>[
        CompiledPromptBlock(
          blockId: 'character_card',
          sourceType: 'character',
          title: '角色设定 · $characterName',
          role: 'system',
          tokenCount: 320,
          priority: 100,
          locked: true,
          excluded: false,
          truncated: false,
          canExclude: false,
          preview: '登录后可实时编译云端完整预设、世界书、剧情状态与历史分块。',
        ),
      ],
      config: previewConfig ?? const ContextCompilerConfig(),
    );
  }

  Future<CompiledPromptAst> saveCompilerConfig(
    ContextCompilerConfig config,
  ) async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance.putJson(
        '/api/chats/$chatId/context-compiler/config',
        config.toJson(),
      );
      return CompiledPromptAst.fromJson(res);
    }
    return compileContextAst(previewConfig: config);
  }

  StoryStateModel _localStoryState = const StoryStateModel();

  Future<StoryStateModel> fetchStoryState() async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance
          .getJson('/api/chats/$chatId/story-state');
      final raw = res['storyState'];
      if (raw is Map) {
        _localStoryState =
            StoryStateModel.fromJson(Map<String, dynamic>.from(raw));
      }
      return _localStoryState;
    }
    return _localStoryState;
  }

  Future<StoryStateModel> updateStoryState(Map<String, dynamic> patch) async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance.putJson(
        '/api/chats/$chatId/story-state',
        patch,
      );
      final raw = res['storyState'];
      if (raw is Map) {
        _localStoryState =
            StoryStateModel.fromJson(Map<String, dynamic>.from(raw));
      }
      return _localStoryState;
    }
    return _localStoryState;
  }

  Future<StoryStateModel> rollbackStoryState(int targetVersion) async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/story-state/rollback',
        <String, dynamic>{'targetVersion': targetVersion},
      );
      final raw = res['storyState'];
      if (raw is Map) {
        _localStoryState =
            StoryStateModel.fromJson(Map<String, dynamic>.from(raw));
      }
      return _localStoryState;
    }
    return _localStoryState;
  }

  Future<List<WorldlineNodeModel>> fetchWorldlineTree() async {
    final chatId = await _ensureRemoteChatId();
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance
          .getJson('/api/chats/$chatId/worldlines');
      final raw = res['worldlines'];
      if (raw is List) {
        final list = raw
            .whereType<Map>()
            .map((e) =>
                WorldlineNodeModel.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final activeNode = list.where((n) => n.isActive).firstOrNull;
        if (activeNode != null && mounted) {
          state = state.copyWith(activeWorldlineName: activeNode.name);
        }
        return list;
      }
    }
    return <WorldlineNodeModel>[
      WorldlineNodeModel(
        id: 'main',
        name: '当前主线',
        tag: '主线',
        summary: '初始剧情时间线',
        messageCount: state.messages.length,
        isActive: true,
      ),
    ];
  }

  Future<List<WorldlineNodeModel>> forkWorldline({
    required String name,
    required String tag,
    required String summary,
    String? forkFromMessageId,
    bool switchImmediately = true,
  }) async {
    final chatId = await _ensureRemoteChatId();
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      if (switchImmediately) stopGeneration();
      final res = await TavernApiClient.instance.postJson(
        '/api/chats/$chatId/worldlines/fork',
        <String, dynamic>{
          'name': name.trim().isEmpty ? '新分叉世界线' : name.trim(),
          'tag': tag.trim(),
          'summary': summary.trim(),
          if (forkFromMessageId != null && forkFromMessageId.isNotEmpty)
            'forkFromMessageId': forkFromMessageId,
          'switchImmediately': switchImmediately,
        },
      );
      _lastSyncFingerprint = null;
      final rawMsgs = res['messages'];
      if (rawMsgs is List && mounted) {
        final parsed = rawMsgs
            .whereType<Map<String, dynamic>>()
            .map(_parseServerMessage)
            .toList();
        state = state.copyWith(
          messages: parsed,
          activeWorldlineName: switchImmediately ? name.trim() : null,
          clearStreamError: true,
        );
      }
      final raw = res['worldlines'];
      if (raw is List) {
        return raw
            .whereType<Map>()
            .map((e) =>
                WorldlineNodeModel.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    }
    return fetchWorldlineTree();
  }

  Future<void> switchWorldline(String worldlineId) async {
    stopGeneration();
    final chatId = await _ensureRemoteChatId();
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return;
    }
    final res = await TavernApiClient.instance.postJson(
      '/api/chats/$chatId/worldlines/$worldlineId/switch',
      const <String, dynamic>{},
    );
    _lastSyncFingerprint = null;
    final rawMsgs = res['messages'];
    final rawWls = res['worldlines'];
    String? nextName;
    if (rawWls is List) {
      for (final item in rawWls.whereType<Map>()) {
        if (item['isActive'] == true) {
          nextName = item['name']?.toString();
          break;
        }
      }
    }
    if (rawMsgs is List && mounted) {
      final parsed = rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(_parseServerMessage)
          .toList();
      state = state.copyWith(
        messages: parsed,
        activeWorldlineName: nextName,
        isGenerating: false,
        clearStreamError: true,
      );
    }
  }

  Future<WorldlineDiffResult> diffWorldlines(
    String leftId,
    String rightId,
  ) async {
    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return const WorldlineDiffResult(
        leftName: '左侧',
        rightName: '右侧',
        forkSeq: 0,
        commonPrefixCount: 0,
        divergenceCount: 0,
        rows: <WorldlineDiffRow>[],
      );
    }
    final res = await TavernApiClient.instance.postJson(
      '/api/chats/$chatId/worldlines/diff',
      <String, dynamic>{
        'leftWorldlineId': leftId,
        'rightWorldlineId': rightId,
      },
    );
    return WorldlineDiffResult.fromJson(res);
  }

  Future<void> mergeWorldlineNode(String sourceWorldlineId, int seq) async {
    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return;
    }
    final res = await TavernApiClient.instance.postJson(
      '/api/chats/$chatId/worldlines/merge-node',
      <String, dynamic>{
        'sourceWorldlineId': sourceWorldlineId,
        'seq': seq,
      },
    );
    final rawMsgs = res['messages'];
    if (rawMsgs is List && mounted) {
      final parsed = rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(_parseServerMessage)
          .toList();
      state = state.copyWith(messages: parsed, clearStreamError: true);
    }
  }

  Future<List<WorldlineNodeModel>> deleteWorldline(String worldlineId) async {
    final chatId = state.remoteChatId;
    if (TavernApiClient.instance.hasToken &&
        chatId != null &&
        chatId.isNotEmpty) {
      final res = await TavernApiClient.instance
          .deleteJson('/api/chats/$chatId/worldlines/$worldlineId');
      final raw = res['worldlines'];
      if (raw is List) {
        return raw
            .whereType<Map>()
            .map((e) =>
                WorldlineNodeModel.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    }
    return fetchWorldlineTree();
  }

  Future<GroupTheaterConfig> refreshGroupConfig() async {
    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return state.groupConfig;
    }
    try {
      final res =
          await TavernApiClient.instance.getJson('/api/chats/$chatId/group');
      final cfg = GroupTheaterConfig.fromJson(res);
      if (mounted) {
        state = state.copyWith(groupConfig: cfg);
      }
      return cfg;
    } catch (_) {
      return state.groupConfig;
    }
  }

  Future<GroupTheaterConfig> saveGroupConfig({
    required bool enabled,
    required List<String> memberCharacterIds,
    required GroupTurnPolicy turnPolicy,
    required List<String> mutedCharacterIds,
  }) async {
    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      return state.groupConfig;
    }
    final res = await TavernApiClient.instance.putJson(
      '/api/chats/$chatId/group',
      <String, dynamic>{
        'enabled': enabled,
        'memberCharacterIds': memberCharacterIds,
        'turnPolicy': turnPolicy.apiValue,
        'mutedCharacterIds': mutedCharacterIds,
      },
    );
    final cfg = GroupTheaterConfig.fromJson(res);
    if (mounted) {
      state = state.copyWith(
        groupConfig: cfg,
        clearActiveSpeaker: !cfg.isGroupActive,
      );
    }
    return cfg;
  }

  /// 多角色群聊导演式发言（支持带用户台词，或仅由导演推动下一位角色接话）
  Future<bool> sendGroupTurn({
    String content = '',
    List<String> mentionedCharacterIds = const <String>[],
    String directorInstruction = '',
    int? voiceDurationSec,
  }) =>
      _sendGroupTurn(
        content: content,
        mentionedCharacterIds: mentionedCharacterIds,
        directorInstruction: directorInstruction,
        voiceDurationSec: voiceDurationSec,
      );

  Future<bool> _sendGroupTurn({
    String content = '',
    required List<String> mentionedCharacterIds,
    required String directorInstruction,
    int? voiceDurationSec,
    List<String>? continuingQueue,
  }) async {
    if (!mounted || state.isGenerating) return false;
    final chatId = state.remoteChatId;
    if (!TavernApiClient.instance.hasToken ||
        chatId == null ||
        chatId.isEmpty) {
      state = state.copyWith(streamError: '登录后方可使用多角色群聊剧场。');
      return false;
    }

    final epoch = ++_generationEpoch;
    _cancelPendingStreamFlush();
    _localRawBuffer = '';
    streamingPatchNotifier.value = null;
    state = state.copyWith(
      isGenerating: true,
      clearStreamError: true,
      clearActiveTask: true,
    );
    if (_hasPendingMutations) {
      await _drainPendingMutations();
    }
    if (!_current(epoch)) return false;

    String? taskId;
    final submitCompleter = Completer<void>();
    unawaited(_trackBackgroundOp(submitCompleter.future));
    try {
      final res = await TavernApiClient.instance.postChatRequest(
        '/api/chats/$chatId/group/turn',
        <String, dynamic>{
          'content': content.trim(),
          'mentionedCharacterIds': mentionedCharacterIds,
          'directorInstruction': directorInstruction.trim(),
          if (voiceDurationSec != null) 'voiceDurationSec': voiceDurationSec,
        },
      );
      taskId = res['taskId']?.toString();
      if (!_current(epoch)) {
        await _cleanupOrphanServerTurn(
          regenerate: false,
          taskId: taskId,
          response: res,
        );
        return false;
      }
      if (!submitCompleter.isCompleted) submitCompleter.complete();
      if (taskId == null || taskId.isEmpty) {
        throw const FormatException('缺少群聊任务标识');
      }

      final nextMessages = [...state.messages];
      final rawUser = res['userMessage'];
      if (rawUser is Map<String, dynamic>) {
        nextMessages.add(_parseServerMessage(rawUser));
      }
      final assistant = _parseServerMessage(
        res['assistantMessage'] as Map<String, dynamic>,
      );
      nextMessages.add(assistant.copyWith(isStreaming: true));

      final remaining = continuingQueue ??
          (res['remainingSpeakerIds'] as List?)
              ?.whereType<String>()
              .where((id) => id.isNotEmpty)
              .toList() ??
          const <String>[];
      final speakerMap = res['speaker'];
      final activeSpeakerId = speakerMap is Map
          ? speakerMap['id']?.toString()
          : assistant.speakerCharacterId;

      state = state.copyWith(
        messages: nextMessages,
        activeTaskId: taskId,
        activeSpeakerCharacterId: activeSpeakerId,
        contextTokensUsed: (res['contextTokensUsed'] as num?)?.toInt(),
        contextTokensLimit: (res['contextLimitTokens'] as num?)?.toInt(),
      );
      _subscribeRemoteSse(
        taskId: taskId,
        messageId: assistant.id,
        branchIndex: assistant.activeBranchIndex,
        onCompleted: remaining.isEmpty
            ? null
            : () {
                unawaited(_sendGroupTurn(
                  mentionedCharacterIds: [remaining.first],
                  directorInstruction: directorInstruction,
                  continuingQueue: remaining.sublist(1),
                ));
              },
      );
      return true;
    } catch (_) {
      if (!_current(epoch)) return false;
      _abortTask(taskId);
      state = state.copyWith(
        isGenerating: false,
        clearActiveTask: true,
        streamError: '群聊发言请求失败，草稿已保留，请检查连接后重试。',
        retry: (
          label: '重试群聊发言',
          run: () async {
            await _sendGroupTurn(
              continuingQueue: continuingQueue,
              content: content,
              mentionedCharacterIds: mentionedCharacterIds,
              directorInstruction: directorInstruction,
              voiceDurationSec: voiceDurationSec,
            );
          },
        ),
      );
      return false;
    } finally {
      if (!submitCompleter.isCompleted) submitCompleter.complete();
    }
  }

  @override
  void dispose() {
    _subscriptions.stateNotifier.removeListener(_onChannelChanged);
    _generationEpoch++;
    // 注意：dispose 时绝不中止后端 GenerationHub 任务！
    // 只有用户显式点击「停止生成」才调用 _abortTask，确保移动端退后台或路由重建后服务端照常完成回复并落库。
    _clearRemoteStreamTracking();
    _streamSub?.cancel();
    if (_isLocalStreaming) {
      _isLocalStreaming = false;
      _subscriptions.abortActiveStream();
    }
    _cancelPendingStreamFlush();
    _costEstimateDebounce?.cancel();
    costEstimateNotifier.dispose();
    streamingPatchNotifier.dispose();
    super.dispose();
  }
}

final chatSessionProvider = StateNotifierProvider.family<
    ChatSessionController, ChatSessionState, String>((ref, characterId) {
  final character = ref.watch(characterListProvider.select((characters) {
    for (final c in characters) {
      if (c.id == characterId) {
        return (
          name: c.name,
          enableStatusBar: c.enableStatusBar,
          openingMessage: c.openingMessage,
          initialLocation: c.initialLocation,
          initialAffinity: c.initialAffinity,
        );
      }
    }
    return null;
  }));
  final chatRepo = ref.watch(chatRepositoryProvider);
  final authIdentity = ref.watch(
    authControllerProvider
        .select((s) => (s.user?.id, s.user?.nickname, s.user?.isGuest ?? true)),
  );
  final userId = authIdentity.$1 ?? 'u_guest';
  final userName = authIdentity.$2 ?? '旅人';
  final isSignedInAccount = authIdentity.$1 != null && !authIdentity.$3;
  // 使用 ref.read 避免世界书详情懒加载或书库刷新时重建当前聊天会话并重复拉取服务器
  final downloadedBooks =
      ref.read(worldbookLibraryProvider).booksForUser(userId);
  final altGreetings = ref
          .read(characterListProvider.notifier)
          .getById(characterId)
          ?.alternateGreetings ??
      const <String>[];

  return ChatSessionController(
    characterId: characterId,
    signedIn: isSignedInAccount,
    characterName: character?.name ?? '酒馆主理人',
    userName: userName,
    enableStatusBar: character?.enableStatusBar ?? true,
    chatRepository: chatRepo,
    openingMessage: character?.openingMessage ?? '',
    alternateGreetings: altGreetings,
    initialLocation: character?.initialLocation ?? '酒馆内室',
    initialAffinity: character?.initialAffinity ?? 60,
    downloadedBooks: downloadedBooks,
    onBalanceChanged: () {
      ref.read(authControllerProvider.notifier).refreshProfile();
    },
  );
});
