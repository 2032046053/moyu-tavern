import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../characters/data/mock_character_repository.dart';
import '../data/mock_chat_repository.dart';
import '../domain/chat_message.dart';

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
    required this.chatRepository,
    required String openingMessage,
  }) : super(
          ChatSessionState(
            characterId: characterId,
            messages: [
              ChatMessage(
                id: 'msg_opening',
                role: MessageRole.assistant,
                branches: [openingMessage],
                statusData: const CharacterStatusData(
                  timeText: '23:10 · 微风',
                  location: '初遇之地',
                  mood: '平静 · 略带好奇',
                  affinity: 62,
                  innerThought: '“今晚总算来了个有意思的访客。”',
                ),
                createdAt: DateTime.now(),
              ),
            ],
            lorebooks: const [
              LorebookToggleItem(
                id: 'lb_world',
                title: '主世界观设定',
                keywords: '常驻激活',
                enabled: true,
              ),
              LorebookToggleItem(
                id: 'lb_status',
                title: '原生状态栏协议',
                keywords: '常驻激活 · 好感度/地点',
                enabled: true,
              ),
              LorebookToggleItem(
                id: 'lb_secret',
                title: '隐藏剧情线：旧日星约',
                keywords: '星轨, 预言, 契约',
                enabled: true,
              ),
              LorebookToggleItem(
                id: 'lb_style',
                title: '长文细腻描写加强',
                keywords: '文风增强',
                enabled: false,
              ),
            ],
          ),
        );

  final String characterId;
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
      contextTokensUsed: state.contextTokensUsed + (text.length * 2),
    );

    _startStreamingInto(
      messageId: aiMsgId,
      branchIndex: 0,
      userPrompt: text,
    );
  }

  /// 对最新 AI 回复重新生成一条新分支（Swipe 分支 +1）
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

    final updatedList = [...state.messages]..[state.messages.length - 1] = updatedLast;
    state = state.copyWith(messages: updatedList, isGenerating: true);

    _startStreamingInto(
      messageId: last.id,
      branchIndex: newIndex,
      userPrompt: 'regenerate',
    );
  }

  /// 左右滑动切换分支
  void swipeBranch(String messageId, int delta) {
    if (state.isGenerating) return;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;

    final msg = state.messages[idx];
    if (msg.branchCount <= 1) return;

    final targetIndex = (msg.activeBranchIndex + delta).clamp(0, msg.branchCount - 1);
    if (targetIndex == msg.activeBranchIndex) return;

    final updated = msg.copyWith(activeBranchIndex: targetIndex);
    final updatedList = [...state.messages]..[idx] = updated;
    state = state.copyWith(messages: updatedList);
  }

  /// 中断当前流式输出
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

  /// 编辑指定消息当前分支文本
  void editMessage(String messageId, String newContent) {
    final trimmed = newContent.trim();
    if (trimmed.isEmpty) return;

    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;

    final msg = state.messages[idx];
    final branches = [...msg.branches];
    branches[msg.activeBranchIndex] = trimmed;

    final updatedList = [...state.messages]..[idx] = msg.copyWith(branches: branches);
    state = state.copyWith(messages: updatedList);
  }

  /// 删除指定消息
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
              statusData: result.finalStatus,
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
  final charRepo = ref.watch(characterRepositoryProvider);
  final chatRepo = ref.watch(chatRepositoryProvider);
  final character = charRepo.getById(characterId);
  return ChatSessionController(
    characterId: characterId,
    chatRepository: chatRepo,
    openingMessage: character?.openingMessage ?? '你好，欢迎来到酒馆。',
  );
});
