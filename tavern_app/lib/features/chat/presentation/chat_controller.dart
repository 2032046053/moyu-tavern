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
    required this.messages,
    required this.lorebooks,
    this.temperature = 0.85,
    this.contextTokensUsed = 1280,
    this.contextTokensLimit = 16384,
    this.isGenerating = false,
  });

  final String characterId;
  final String? remoteChatId;
  final String? activeTaskId;
  final List<ChatMessage> messages;
  final List<LorebookToggleItem> lorebooks;
  final double temperature;
  final int contextTokensUsed;
  final int contextTokensLimit;
  final bool isGenerating;

  ChatSessionState copyWith({
    String? remoteChatId,
    String? activeTaskId,
    bool clearActiveTask = false,
    List<ChatMessage>? messages,
    List<LorebookToggleItem>? lorebooks,
    double? temperature,
    int? contextTokensUsed,
    bool? isGenerating,
  }) {
    return ChatSessionState(
      characterId: characterId,
      remoteChatId: remoteChatId ?? this.remoteChatId,
      activeTaskId: clearActiveTask ? null : (activeTaskId ?? this.activeTaskId),
      messages: messages ?? this.messages,
      lorebooks: lorebooks ?? this.lorebooks,
      temperature: temperature ?? this.temperature,
      contextTokensUsed: contextTokensUsed ?? this.contextTokensUsed,
      contextTokensLimit: contextTokensLimit,
      isGenerating: isGenerating ?? this.isGenerating,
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
                  keywords: '含 ${b.entries.length} 词条 · 账号已入库',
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
  int _variantCounter = 0;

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

  Future<void> _loadRemoteSession() async {
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/chats/by-character/$characterId',
      );
      if (!mounted) return;
      final chatObj = res['chat'] as Map<String, dynamic>?;
      final rawMsgs = res['messages'];
      final rawLbs = res['lorebooks'];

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
        messages: parsedMsgs.isEmpty ? state.messages : parsedMsgs,
        lorebooks: parsedLbs,
      );
    } catch (_) {}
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
      final res = await TavernApiClient.instance.postJson(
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

  void _subscribeRemoteSse({
    required String taskId,
    required String messageId,
    required int branchIndex,
  }) {
    _streamSub?.cancel();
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
          branches[branchIndex] = fullContent;
          final updated = [...state.messages]
            ..[idx] = msg.copyWith(branches: branches, isStreaming: true);
          state = state.copyWith(messages: updated);
        } else if (frame.event == 'done') {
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
          state = state.copyWith(
            messages: updated,
            isGenerating: false,
            clearActiveTask: true,
            contextTokensUsed: state.contextTokensUsed + 220,
          );
        } else if (frame.event == 'error') {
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
        final res = await TavernApiClient.instance.postJson(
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
  final downloadedBooks =
      ref.watch(worldbookLibraryProvider).booksForUser(userId);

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
