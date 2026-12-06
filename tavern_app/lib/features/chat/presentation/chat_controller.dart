import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../worldbook/domain/worldbook_package.dart';
import '../../worldbook/presentation/worldbook_controller.dart';
import '../data/mock_chat_repository.dart';
import '../domain/chat_message.dart';

/// 替换酒馆常见 {{char}} 与 {{user}} 宏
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
    required this.messages,
    required this.lorebooks,
    this.temperature = 0.85,
    this.contextTokensUsed = 1280,
    this.contextTokensLimit = 16384,
    this.isGenerating = false,
  });

  final String characterId;
  final List<ChatMessage> messages;
  final List<LorebookToggleItem> lorebooks;
  final double temperature;
  final int contextTokensUsed;
  final int contextTokensLimit;
  final bool isGenerating;

  ChatSessionState copyWith({
    List<ChatMessage>? messages,
    List<LorebookToggleItem>? lorebooks,
    double? temperature,
    int? contextTokensUsed,
    bool? isGenerating,
  }) {
    return ChatSessionState(
      characterId: characterId,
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
              const LorebookToggleItem(
                id: 'lb_status',
                title: '原生状态栏协议',
                keywords: '常驻激活 · 好感度/地点',
                enabled: true,
              ),
              // 自动合并当前账号从「世界书库」免费下载的所有角色世界书
              ...downloadedBooks.map(
                (b) => LorebookToggleItem(
                  id: 'dl_${b.id}',
                  title: '【书库】${b.title}',
                  keywords: '含 ${b.entries.length} 词条 · 账号已入库',
                  enabled: true,
                ),
              ),
            ],
          ),
        );

  final String characterId;
  final String characterName;
  final String userName;
  final bool enableStatusBar;
  final ChatRepository chatRepository;
  StreamSubscription<String>? _streamSub;
  int _variantCounter = 0;

  void sendUserMessage(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty || state.isGenerating) return;

    final userMsg = ChatMessage(
      id: 'user_${DateTime.now().microsecondsSinceEpoch}',
      role: MessageRole.user,
      branches: [text],
      createdAt: DateTime.now(),
    );

    _appendAssistantReplyAfter(userMsg, text);
  }

  /// 发送用户语音消息（带时长与真机录音文件路径）
  void sendVoiceMessage({
    required int durationSec,
    String? filePath,
  }) {
    if (state.isGenerating) return;
    final cleanSec = durationSec.clamp(1, 60);

    final voiceMsg = ChatMessage(
      id: 'voice_${DateTime.now().microsecondsSinceEpoch}',
      role: MessageRole.user,
      branches: ['[语音消息 ${cleanSec}"]'],
      voiceDurationSec: cleanSec,
      voiceFilePath: filePath,
      createdAt: DateTime.now(),
    );

    _appendAssistantReplyAfter(voiceMsg, 'voice_message_${cleanSec}s');
  }

  void _appendAssistantReplyAfter(ChatMessage userMsg, String promptKey) {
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

    _startStreamingInto(
      messageId: aiMsgId,
      branchIndex: 0,
      userPrompt: promptKey,
    );
  }

  void regenerateLastAssistantMessage() {
    if (state.isGenerating || state.messages.isEmpty) return;
    final last = state.messages.last;
    if (last.role != MessageRole.assistant) return;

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

    _startStreamingInto(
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
  }

  void stopGeneration() {
    _streamSub?.cancel();
    _streamSub = null;

    final updatedList = state.messages.map((m) {
      if (m.isStreaming) {
        return m.copyWith(isStreaming: false);
      }
      return m;
    }).toList();

    state = state.copyWith(messages: updatedList, isGenerating: false);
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
  }

  void deleteMessage(String messageId) {
    if (state.isGenerating) return;
    final updatedList = state.messages.where((m) => m.id != messageId).toList();
    state = state.copyWith(messages: updatedList);
  }

  void toggleLorebook(String lorebookId) {
    final updated = state.lorebooks
        .map((item) =>
            item.id == lorebookId ? item.copyWith(enabled: !item.enabled) : item)
        .toList();
    state = state.copyWith(lorebooks: updated);
  }

  void setTemperature(double value) {
    state = state.copyWith(temperature: value.clamp(0.1, 1.5));
  }

  void _startStreamingInto({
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
      onError: (_) {
        stopGeneration();
      },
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
