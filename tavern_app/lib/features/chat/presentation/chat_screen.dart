import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/portrait_backdrop.dart';
import '../../characters/data/mock_character_repository.dart';
import '../domain/chat_message.dart';
import 'chat_controller.dart';
import 'widgets/chat_input_bar.dart';
import 'widgets/message_item.dart';
import 'widgets/session_control_drawer.dart';

/// 核心聊天页面
/// - 全屏角色立绘底衬 + 半透明毛玻璃顶栏/消息/底栏
/// - reverse: true 倒序列表保证软键盘弹起跟手、流式输出不跳动
/// - 支持右滑呼出「当前会话控制抽屉」
class ChatScreen extends ConsumerWidget {
  const ChatScreen({
    super.key,
    required this.characterId,
  });

  final String characterId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final character = ref.watch(characterRepositoryProvider).getById(characterId);
    if (character == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('未找到该角色卡'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => context.pop(),
                child: const Text('返回书架'),
              ),
            ],
          ),
        ),
      );
    }

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final session = ref.watch(chatSessionProvider(characterId));
    final controller = ref.read(chatSessionProvider(characterId).notifier);

    final messages = session.messages;
    final latestAssistantId = messages.isNotEmpty &&
            messages.last.role == MessageRole.assistant
        ? messages.last.id
        : null;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: tokens.scaffoldBg,
      endDrawer: SessionControlDrawer(character: character),
      body: PortraitBackdrop(
        character: character,
        dimOpacity: prefs.backdropDim,
        child: Column(
          children: [
            // 顶部极简毛玻璃导航栏
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                child: GlassSurface(
                  blur: prefs.glassBlur,
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 18,
                          color: tokens.primaryText,
                        ),
                        onPressed: () => context.pop(),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              character.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            Text(
                              session.isGenerating
                                  ? '正在回应你的话语…'
                                  : character.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: session.isGenerating
                                    ? character.accentColor
                                    : tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      // 快速切换阅读模式按钮
                      IconButton(
                        tooltip: '切换沉浸/气泡模式',
                        icon: Icon(
                          prefs.readingMode == ReadingMode.immersive
                              ? Icons.auto_stories_rounded
                              : Icons.chat_bubble_outline_rounded,
                          size: 19,
                          color: tokens.primaryText,
                        ),
                        onPressed: () {
                          final next = prefs.readingMode == ReadingMode.immersive
                              ? ReadingMode.bubble
                              : ReadingMode.immersive;
                          ref
                              .read(uiPreferencesProvider.notifier)
                              .setReadingMode(next);
                        },
                      ),
                      // 打开右侧会话控制抽屉
                      Builder(
                        builder: (scaffoldCtx) => IconButton(
                          tooltip: '会话与外观控制',
                          icon: Icon(
                            Icons.tune_rounded,
                            size: 20,
                            color: tokens.primaryText,
                          ),
                          onPressed: () =>
                              Scaffold.of(scaffoldCtx).openEndDrawer(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 聊天内容区（倒序渲染，确保新消息与软键盘跟手）
            Expanded(
              child: GestureDetector(
                onTap: () => FocusScope.of(context).unfocus(),
                child: ListView.builder(
                  reverse: true,
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.only(top: 10, bottom: 14),
                  itemCount: messages.length,
                  itemBuilder: (context, reversedIndex) {
                    final msg = messages[messages.length - 1 - reversedIndex];
                    return ChatMessageItem(
                      key: ValueKey(msg.id),
                      message: msg,
                      characterName: character.name,
                      accentColor: character.accentColor,
                      isLatestAssistant: msg.id == latestAssistantId,
                      prefs: prefs,
                      onSwipeBranch: (delta) =>
                          controller.swipeBranch(msg.id, delta),
                      onRegenerate: controller.regenerateLastAssistantMessage,
                      onEdit: (newText) => controller.editMessage(msg.id, newText),
                      onDelete: () => controller.deleteMessage(msg.id),
                    );
                  },
                ),
              ),
            ),

            // 底部悬浮输入栏
            ChatInputBar(
              isGenerating: session.isGenerating,
              accentColor: character.accentColor,
              blur: prefs.glassBlur,
              onSend: controller.sendUserMessage,
              onStop: controller.stopGeneration,
            ),
          ],
        ),
      ),
    );
  }
}
