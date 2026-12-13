import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/local_subscription_service.dart';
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
  final BillingReceipt? lastBillingReceipt;
  final String? streamError;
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
    BillingReceipt? lastBillingReceipt,
    bool clearBillingReceipt = false,
    String? streamError,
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
    this.onBalanceChanged,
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
  final VoidCallback? onBalanceChanged;

  /// 流式正文局部更新通道：仅由当前正在生成的消息气泡订阅，避免每次 chunk 重建整个聊天页
  final ValueNotifier<StreamingMessagePatch?> streamingPatchNotifier =
      ValueNotifier<StreamingMessagePatch?>(null);

  int _generationToken = 0;
  StreamSubscription<dynamic>? _streamSub;
  Timer? _streamFlushTimer;
  String? _pendingStreamContent;
  String? _pendingStreamMessageId;
  int _pendingStreamBranchIndex = 0;
  DateTime _lastStreamFlushAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _variantCounter = 0;
  bool _isLocalStreaming = false;
  String? _localStreamChatId;
  String? _localStreamMessageId;
  int _localStreamBranchIndex = 0;
  String _localRawBuffer = '';

  static const int _initialHistoryPageSize = 60;
  static const int _olderHistoryPageSize = 50;
  static const Duration _streamUiThrottle = Duration(milliseconds: 60);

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
    if (localSubscriptionManager.state.isActive) {
      final aiMsg = ChatMessage(
        id: 'ai_${DateTime.now().microsecondsSinceEpoch}',
        role: MessageRole.assistant,
        branches: const [''],
        createdAt: DateTime.now(),
        isStreaming: true,
      );
      final nextMsgs = [...state.messages, userMsg, aiMsg];
      _generationToken++;
      streamingPatchNotifier.value = null;
      state = state.copyWith(
        messages: nextMsgs,
        isGenerating: true,
        clearStreamError: true,
      );
      _startLocalSubscriptionStream(
        chatId: null,
        messageId: aiMsg.id,
        branchIndex: 0,
        promptMessages: _buildOfflineLocalPromptMessages(
          nextMsgs.sublist(0, nextMsgs.length - 1),
        ),
      );
      return;
    }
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
    final subState = localSubscriptionManager.state;
    _generationToken++;
    streamingPatchNotifier.value = null;
    state = state.copyWith(isGenerating: true, clearStreamError: true);

    if (subState.isActive) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/chats/$chatId/messages/prepare',
          {
            'content': content,
            if (voiceDurationSec != null) 'voiceDurationSec': voiceDurationSec,
            'localModel': subState.activeModelId,
            if (subState.activeModel != null)
              'localContextLimit': subState.activeModel!.inferredContextTokens,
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
        final aiMsg = _parseServerMessage(
          res['assistantMessage'] as Map<String, dynamic>,
        );
        final branchIndex = (res['branchIndex'] as num?)?.toInt() ?? 0;
        final promptMessages = _parsePromptMessages(res['promptMessages']);

        state = state.copyWith(
          messages: [...state.messages, userMsg, aiMsg],
          clearActiveTask: true,
          contextTokensUsed:
              (res['contextTokensUsed'] as num?)?.toInt() ??
                  state.contextTokensUsed,
          contextTokensLimit:
              (res['contextLimitTokens'] as num?)?.toInt() ??
                  state.contextTokensLimit,
          isGenerating: true,
          clearStreamError: true,
        );

        _startLocalSubscriptionStream(
          chatId: chatId,
          messageId: aiMsg.id,
          branchIndex: branchIndex,
          promptMessages: promptMessages,
        );
      } catch (e) {
        state = state.copyWith(
          isGenerating: false,
          clearActiveTask: true,
          streamError: '准备本机订阅上下文失败：$e',
        );
      }
      return;
    }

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
        clearStreamError: true,
      );

      _subscribeRemoteSse(
        taskId: taskId,
        messageId: aiMsg.id,
        branchIndex: 0,
      );
    } catch (_) {
      state = state.copyWith(
        isGenerating: false,
        clearActiveTask: true,
        streamError: '发送请求失败，请检查网络连接后重试',
      );
    }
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
      final text = m.activeContent.trim();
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
    final token = _generationToken;
    _lastStreamFlushAt = DateTime.fromMillisecondsSinceEpoch(0);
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
    }) async {
      if (!mounted || token != _generationToken) return;
      _isLocalStreaming = false;
      final raw = _localRawBuffer;
      var finalContent = stripPartialLocalStatusForDisplay(raw);
      CharacterStatusData? statusObj;

      if (status == 'error' && finalContent.isEmpty) {
        finalContent = '*${errorMessage ?? '本机订阅生成失败'}*';
      }

      if (chatId != null && TavernApiClient.instance.hasToken) {
        try {
          final committed = await TavernApiClient.instance.postJson(
            '/api/chats/$chatId/messages/$messageId/commit-local',
            {
              'branchIndex': branchIndex,
              'rawContent': raw.isNotEmpty ? raw : finalContent,
              'status': status,
              if (usageMap != null) 'usage': usageMap,
            },
          );
          if (!mounted || token != _generationToken) return;
          final committedText = (committed['content'] ?? '').toString();
          if (committedText.isNotEmpty) {
            finalContent = committedText;
          }
          statusObj = _parseStatus(committed['statusData']);
        } catch (_) {
          // 云端回写瞬时失败时仍保留本机已生成内容，绝不丢失回复
        }
      }

      if (!mounted || token != _generationToken) return;
      final updated = _mergeBufferedStreamIntoMessages(
        messageId: messageId,
        branchIndex: branchIndex,
        overrideContent: finalContent,
        statusData: statusObj,
        markNotStreaming: true,
      );
      _cancelPendingStreamFlush();
      streamingPatchNotifier.value = null;

      final receipt = (usageMap != null && usageMap.isNotEmpty)
          ? BillingReceipt.fromMap({
              ...usageMap,
              'model': localSubscriptionManager.state.activeModelId,
            })
          : null;
      final realTokens = receipt?.resolvedTotalTokens;
      final estimatedTokens = state.contextTokensUsed +
          (finalContent.length * 0.6).round().clamp(16, 4000);

      state = state.copyWith(
        lastBilling: receipt?.formatSummary() ?? state.lastBilling,
        lastBillingReceipt: receipt ?? state.lastBillingReceipt,
        messages: updated,
        isGenerating: false,
        clearActiveTask: true,
        streamError: status == 'error' ? errorMessage : null,
        clearStreamError: status != 'error',
        contextTokensUsed:
            (realTokens != null && realTokens > 0) ? realTokens : estimatedTokens,
      );

      if (localSubscriptionManager.state.isGemini) {
        unawaited(localSubscriptionManager.refreshGeminiQuota());
      }
    }

    var completed = false;
    _streamSub = localSubscriptionManager
        .streamCompletion(promptMessages)
        .listen(
      (event) {
        if (!mounted || token != _generationToken) return;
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

        final elapsed = DateTime.now().difference(_lastStreamFlushAt);
        if (elapsed >= _streamUiThrottle) {
          _applyPendingStreamFlush();
        } else if (_streamFlushTimer == null) {
          _streamFlushTimer = Timer(
            _streamUiThrottle - elapsed,
            () {
              if (!mounted || token != _generationToken) return;
              _applyPendingStreamFlush();
            },
          );
        }
      },
      onError: (Object err) {
        if (completed || !mounted || token != _generationToken) return;
        completed = true;
        unawaited(
          finishStream(
            status: 'error',
            errorMessage: err.toString(),
          ),
        );
      },
      onDone: () {
        if (completed || !mounted || token != _generationToken) return;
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

    final current = streamingPatchNotifier.value;
    if (current != null &&
        current.messageId == msgId &&
        current.branchIndex == branchIdx &&
        current.content == content) {
      return;
    }
    _lastStreamFlushAt = DateTime.now();
    streamingPatchNotifier.value = StreamingMessagePatch(
      messageId: msgId,
      branchIndex: branchIdx,
      content: content,
    );
  }

  List<ChatMessage> _mergeBufferedStreamIntoMessages({
    String? messageId,
    int? branchIndex,
    String? overrideContent,
    CharacterStatusData? statusData,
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

  void _subscribeRemoteSse({
    required String taskId,
    required String messageId,
    required int branchIndex,
  }) {
    _streamSub?.cancel();
    _cancelPendingStreamFlush();
    final token = _generationToken;
    var receivedTerminalEvent = false;
    _lastStreamFlushAt = DateTime.fromMillisecondsSinceEpoch(0);
    streamingPatchNotifier.value = null;

    void handleUnexpectedDisconnect() {
      if (!mounted || token != _generationToken || receivedTerminalEvent) return;
      if (!state.isGenerating) return;
      receivedTerminalEvent = true;
      final updated = _mergeBufferedStreamIntoMessages(
        messageId: messageId,
        branchIndex: branchIndex,
        markNotStreaming: true,
      );
      _cancelPendingStreamFlush();
      streamingPatchNotifier.value = null;
      state = state.copyWith(
        messages: updated,
        isGenerating: false,
        clearActiveTask: true,
        streamError: '流式连接中断，已保留当前已生成内容，可点击重试继续',
      );
    }

    _streamSub = TavernApiClient.instance.subscribeTaskSse(taskId).listen(
      (frame) {
        if (!mounted || token != _generationToken) return;
        final idx = state.messages.indexWhere((m) => m.id == messageId);
        if (idx == -1) return;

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
              () {
                if (!mounted || token != _generationToken) return;
                _applyPendingStreamFlush();
              },
            );
          }
        } else if (frame.event == 'done') {
          receivedTerminalEvent = true;
          final msg = state.messages[idx];
          final fallbackBranch =
              branchIndex < msg.branches.length ? msg.branches[branchIndex] : '';
          final finalContent = (frame.data['content'] ??
                  _pendingStreamContent ??
                  streamingPatchNotifier.value?.content ??
                  fallbackBranch)
              .toString();
          final statusObj = _parseStatus(frame.data['statusData']);
          final updated = _mergeBufferedStreamIntoMessages(
            messageId: messageId,
            branchIndex: branchIndex,
            overrideContent: finalContent,
            statusData: statusObj,
            markNotStreaming: true,
          );
          _cancelPendingStreamFlush();
          streamingPatchNotifier.value = null;

          final bill = frame.data['billing'];
          final receipt = bill is Map ? BillingReceipt.fromMap(bill) : null;
          final realTokens = receipt?.resolvedTotalTokens;
          final estimatedTokens = state.contextTokensUsed +
              (finalContent.length * 0.6).round().clamp(16, 4000);
          final nextContextTokens =
              (realTokens != null && realTokens > 0) ? realTokens : estimatedTokens;

          state = state.copyWith(
            lastBilling: receipt?.formatSummary() ?? state.lastBilling,
            lastBillingReceipt: receipt,
            messages: updated,
            isGenerating: false,
            clearActiveTask: true,
            clearStreamError: true,
            contextTokensUsed: nextContextTokens,
          );
          if (receipt?.balanceAfter != null) {
            onBalanceChanged?.call();
          }
        } else if (frame.event == 'error') {
          receivedTerminalEvent = true;
          final errText = (frame.data['message'] ?? '生成异常').toString();
          final existingBuffered = _pendingStreamContent ??
              streamingPatchNotifier.value?.content ??
              '';
          final msg = state.messages[idx];
          final existingStored =
              branchIndex < msg.branches.length ? msg.branches[branchIndex] : '';
          final resolvedText = existingBuffered.isNotEmpty
              ? existingBuffered
              : (existingStored.isNotEmpty ? existingStored : '*$errText*');
          final updated = _mergeBufferedStreamIntoMessages(
            messageId: messageId,
            branchIndex: branchIndex,
            overrideContent: resolvedText,
            markNotStreaming: true,
          );
          _cancelPendingStreamFlush();
          streamingPatchNotifier.value = null;
          state = state.copyWith(
            messages: updated,
            isGenerating: false,
            clearActiveTask: true,
            streamError: errText,
          );
        }
      },
      onError: (_) => handleUnexpectedDisconnect(),
      onDone: handleUnexpectedDisconnect,
    );
  }

  Future<void> regenerateLastAssistantMessage() async {
    if (state.isGenerating || state.messages.isEmpty) return;
    final last = state.messages.last;
    if (last.role != MessageRole.assistant) return;

    if (TavernApiClient.instance.hasToken && state.remoteChatId != null) {
      final subState = localSubscriptionManager.state;
      _generationToken++;
      streamingPatchNotifier.value = null;
      state = state.copyWith(isGenerating: true, clearStreamError: true);
      if (subState.isActive) {
        try {
          final res = await TavernApiClient.instance.postJson(
            '/api/chats/${state.remoteChatId}/regenerate/prepare',
            {
              'localModel': subState.activeModelId,
              if (subState.activeModel != null)
                'localContextLimit':
                    subState.activeModel!.inferredContextTokens,
            },
          );
          final updatedAi = _parseServerMessage(
            res['assistantMessage'] as Map<String, dynamic>,
          );
          final branchIndex = (res['branchIndex'] as num?)?.toInt() ??
              updatedAi.activeBranchIndex;
          final promptMessages = _parsePromptMessages(res['promptMessages']);
          final list = [...state.messages]
            ..[state.messages.length - 1] = updatedAi;
          state = state.copyWith(
            messages: list,
            clearActiveTask: true,
            isGenerating: true,
            clearStreamError: true,
          );
          _startLocalSubscriptionStream(
            chatId: state.remoteChatId,
            messageId: updatedAi.id,
            branchIndex: branchIndex,
            promptMessages: promptMessages,
          );
          return;
        } catch (e) {
          state = state.copyWith(
            isGenerating: false,
            streamError: '准备本机订阅重生成失败：$e',
          );
          return;
        }
      }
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
          clearStreamError: true,
        );
        _subscribeRemoteSse(
          taskId: taskId,
          messageId: updatedAi.id,
          branchIndex: updatedAi.activeBranchIndex,
        );
        return;
      } catch (_) {
        state = state.copyWith(
          isGenerating: false,
          streamError: '重新生成请求失败，请稍后重试',
        );
        return;
      }
    }

    _generationToken++;
    streamingPatchNotifier.value = null;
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
    if (localSubscriptionManager.state.isActive) {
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
    _generationToken++;
    _streamSub?.cancel();
    _streamSub = null;
    final wasLocal = _isLocalStreaming;
    final localChatId = _localStreamChatId;
    final localMsgId = _localStreamMessageId;
    final localBranchIdx = _localStreamBranchIndex;
    final localPartial = stripPartialLocalStatusForDisplay(_localRawBuffer);
    _isLocalStreaming = false;
    if (wasLocal) {
      localSubscriptionManager.abortActiveStream();
    }

    final updatedList = _mergeBufferedStreamIntoMessages(markNotStreaming: true);
    _cancelPendingStreamFlush();
    streamingPatchNotifier.value = null;

    if (wasLocal &&
        localChatId != null &&
        localMsgId != null &&
        TavernApiClient.instance.hasToken) {
      TavernApiClient.instance
          .postJson(
            '/api/chats/$localChatId/messages/$localMsgId/commit-local',
            {
              'branchIndex': localBranchIdx,
              'rawContent': localPartial,
              'status': 'aborted',
            },
          )
          .catchError((_) => const <String, dynamic>{});
    }

    final taskId = state.activeTaskId;
    if (taskId != null && TavernApiClient.instance.hasToken) {
      TavernApiClient.instance
          .postJson('/api/tasks/$taskId/abort', const {})
          .catchError((_) => const <String, dynamic>{});
    }

    state = state.copyWith(
      messages: updatedList,
      isGenerating: false,
      clearActiveTask: true,
    );
  }

  void clearStreamError() {
    if (state.streamError == null) return;
    state = state.copyWith(clearStreamError: true);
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
    _generationToken++;
    streamingPatchNotifier.value = null;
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
    final token = _generationToken;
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
        if (!mounted || token != _generationToken) return;
        buffer.write(chunk);
        _pendingStreamContent = buffer.toString();
        _pendingStreamMessageId = messageId;
        _pendingStreamBranchIndex = branchIndex;
        _applyPendingStreamFlush();
      },
      onDone: () {
        if (!mounted || token != _generationToken) return;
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
        if (!mounted || token != _generationToken) return;
        stopGeneration();
      },
    );
  }

  @override
  void dispose() {
    _generationToken++;
    _streamSub?.cancel();
    if (_isLocalStreaming) {
      _isLocalStreaming = false;
      localSubscriptionManager.abortActiveStream();
    }
    _cancelPendingStreamFlush();
    streamingPatchNotifier.dispose();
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
  final authIdentity = ref.watch(
    authControllerProvider.select((s) => (s.user?.id, s.user?.nickname)),
  );
  final userId = authIdentity.$1 ?? 'u_guest';
  final userName = authIdentity.$2 ?? '旅人';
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
    onBalanceChanged: () {
      ref.read(authControllerProvider.notifier).refreshProfile();
    },
  );
});
