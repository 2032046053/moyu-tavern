import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../chat/presentation/widgets/styled_message_bubble.dart';
import '../domain/companion_models.dart';
import 'companion_group_controller.dart';
import 'companion_preferences.dart';

/// 角色手机群聊界面（支持 2-5 名角色同屏互动、@点名、贴纸表情与跨端自适应布局）
class CompanionGroupChatScreen extends ConsumerStatefulWidget {
  const CompanionGroupChatScreen({
    super.key,
    required this.groupId,
  });

  final String groupId;

  @override
  ConsumerState<CompanionGroupChatScreen> createState() =>
      _CompanionGroupChatScreenState();
}

class _CompanionGroupChatScreenState
    extends ConsumerState<CompanionGroupChatScreen> {
  final TextEditingController _inputCtrl = TextEditingController();
  late final FocusNode _inputFocus = FocusNode(onKeyEvent: _handleKeyEvent);
  final ScrollController _scrollCtrl = ScrollController();
  final Set<String> _mentionedIds = <String>{};
  CompanionGroupMessageModel? _replyingTo;

  @override
  void dispose() {
    _inputCtrl.dispose();
    _inputFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    _submitText();
    return KeyEventResult.handled;
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _submitText() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    _inputCtrl.clear();
    final mentions = _mentionedIds.toList();
    final replyTarget = _replyingTo;
    setState(() {
      _mentionedIds.clear();
      _replyingTo = null;
    });
    final ok = await ref
        .read(companionGroupChatProvider(widget.groupId).notifier)
        .sendMessage(
          msgType: 'text',
          content: text,
          mentions: mentions,
          replyTo: replyTarget != null
              ? {
                  'id': replyTarget.id,
                  'speakerName': replyTarget.isUser ? '我' : replyTarget.speakerName,
                  'content': replyTarget.content,
                }
              : null,
        );
    if (ok && mounted) _scrollToBottom();
  }

  Future<void> _openStickerSheet() async {
    final tokens = context.tavernTokens;
    final picked = await showTavernAdaptiveModal<CompanionStickerOption>(
      context: context,
      desktopMaxWidth: 460,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: tokens.glassBorder),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Text('🦊', style: TextStyle(fontSize: 20)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '群聊萌宠贴纸',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(ctx),
                  icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 290,
              child: GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                ),
                itemCount: CompanionStickerOption.catalog.length,
                itemBuilder: (_, idx) {
                  final st = CompanionStickerOption.catalog[idx];
                  return InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => Navigator.pop(ctx, st),
                    child: CompanionStickerArt(
                      stickerId: st.id,
                      size: 74,
                      onTap: () => Navigator.pop(ctx, st),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final mentions = _mentionedIds.toList();
    setState(() => _mentionedIds.clear());
    final ok = await ref
        .read(companionGroupChatProvider(widget.groupId).notifier)
        .sendMessage(
          msgType: 'sticker',
          content: '[${picked.label}]',
          payload: {'stickerId': picked.id, 'label': picked.label},
          mentions: mentions,
        );
    if (ok && mounted) _scrollToBottom();
  }

  void _toggleMention(CompanionGroupMemberModel member) {
    final tag = '@${member.name} ';
    setState(() {
      if (_mentionedIds.contains(member.characterId)) {
        _mentionedIds.remove(member.characterId);
      } else {
        _mentionedIds.add(member.characterId);
        if (!_inputCtrl.text.contains('@${member.name}')) {
          _inputCtrl.text = '${_inputCtrl.text}$tag';
          _inputCtrl.selection = TextSelection.fromPosition(
            TextPosition(offset: _inputCtrl.text.length),
          );
        }
      }
    });
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final state = ref.watch(companionGroupChatProvider(widget.groupId));
    final prefs = ref.watch(companionPreferencesProvider).valueOrNull ??
        CompanionPreferences.defaults;
    final group = state.group;
    final members = group?.members ?? const <CompanionGroupMemberModel>[];
    final memberMap = <String, CompanionGroupMemberModel>{
      for (final m in members) m.characterId: m,
    };
    final isWide = MediaQuery.sizeOf(context).width >= 840;

    Widget stage = Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            // 顶部群聊导航栏
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () {
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go('/');
                      }
                    },
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    color: tokens.primaryText,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(
                              group?.avatarEmoji ?? '✨',
                              style: const TextStyle(fontSize: 16),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                group?.name ?? '角色群聊',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '(${members.length})',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: tokens.secondaryText,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          state.isSending
                              ? '对方正在输入…'
                              : members.map((m) => m.name).join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: state.isSending
                                ? tokens.accent
                                : tokens.secondaryText,
                            fontWeight: state.isSending
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_horiz_rounded, color: tokens.primaryText),
                    onSelected: (v) async {
                      if (v == 'clear') {
                        await ref
                            .read(companionGroupChatProvider(widget.groupId).notifier)
                            .clearMessages();
                      } else if (v == 'delete') {
                        await ref
                            .read(companionGroupListProvider.notifier)
                            .deleteGroup(widget.groupId);
                        if (context.mounted) {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/');
                          }
                        }
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'clear', child: Text('🧹 清空群聊记录')),
                      PopupMenuItem(value: 'delete', child: Text('解散该群聊')),
                    ],
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: tokens.glassBorder),

            // 群聊气泡流
            Expanded(
              child: state.isLoading && state.messages.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : ListView.builder(
                      controller: _scrollCtrl,
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                      itemCount: state.messages.length,
                      itemBuilder: (_, revIdx) {
                        final msg =
                            state.messages[state.messages.length - 1 - revIdx];
                        final member = memberMap[msg.speakerCharacterId];
                        return _GroupMessageBubble(
                          message: msg,
                          member: member,
                          bubbleStyle: prefs.bubbleStyle,
                          onLongPress: () {
                            setState(() => _replyingTo = msg);
                            _inputFocus.requestFocus();
                          },
                        );
                      },
                    ),
            ),

            if (state.error != null && state.error!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                child: Text(
                  state.error!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),

            // @角色 快捷点名栏
            if (members.isNotEmpty)
              SizedBox(
                height: 36,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  itemCount: members.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final m = members[idx];
                    final selected = _mentionedIds.contains(m.characterId);
                    return FilterChip(
                      key: Key('group_mention_${m.characterId}'),
                      selected: selected,
                      label: Text('@${m.name}', style: const TextStyle(fontSize: 12)),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _toggleMention(m),
                    );
                  },
                ),
              ),

            if (_replyingTo != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: tokens.surfaceGlass,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: tokens.glassBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.reply_rounded, size: 15, color: tokens.accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '引用 ${_replyingTo!.isUser ? "我" : _replyingTo!.speakerName}：${_replyingTo!.content}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: tokens.primaryText),
                        ),
                      ),
                      InkWell(
                        onTap: () => setState(() => _replyingTo = null),
                        child: Icon(Icons.close_rounded, size: 16, color: tokens.secondaryText),
                      ),
                    ],
                  ),
                ),
              ),

            // 底部输入栏
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Container(
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: tokens.glassBorder),
                ),
                padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('group_chat_input'),
                        controller: _inputCtrl,
                        focusNode: _inputFocus,
                        minLines: 1,
                        maxLines: 4,
                        style: TextStyle(fontSize: 15, color: tokens.primaryText),
                        decoration: InputDecoration(
                          hintText: '在群里说点什么，或点上方 @角色…',
                          hintStyle: TextStyle(
                            color: tokens.secondaryText,
                            fontSize: 14,
                          ),
                          border: InputBorder.none,
                          isDense: true,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('group_sticker_btn'),
                      tooltip: '发送贴纸',
                      onPressed: state.isSending ? null : _openStickerSheet,
                      icon: Icon(
                        Icons.emoji_emotions_outlined,
                        color: tokens.secondaryText,
                        size: 22,
                      ),
                    ),
                    IconButton(
                      key: const Key('group_send_btn'),
                      tooltip: '发送',
                      onPressed: state.isSending ? null : _submitText,
                      icon: Icon(
                        Icons.send_rounded,
                        color: state.isSending ? tokens.secondaryText : tokens.accent,
                        size: 21,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [tokens.scaffoldBg, tokens.surfaceElevated],
        ),
      ),
      child: isWide
          ? Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  decoration: BoxDecoration(
                    color: tokens.surfaceElevated.withOpacityCompat(0.92),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: tokens.glassBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: stage,
                ),
              ),
            )
          : stage,
    );
  }
}

class _GroupMessageBubble extends StatelessWidget {
  const _GroupMessageBubble({
    required this.message,
    required this.member,
    required this.bubbleStyle,
    this.onLongPress,
  });

  final CompanionGroupMessageModel message;
  final CompanionGroupMemberModel? member;
  final ChatBubbleCustomization bubbleStyle;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    final tokens = context.tavernTokens;
    final accent = member?.accentColor ?? tokens.accent;
    final speakerName =
        member?.name ?? (message.speakerName.isNotEmpty ? message.speakerName : '群友');

    return LayoutBuilder(
      builder: (context, box) {
        final avail = (box.maxWidth - (isUser ? 0.0 : 44.0)).clamp(180.0, 1200.0);
        final maxW = (avail * 0.78).clamp(160.0, 340.0);

        Widget content;
        if (message.msgType == 'sticker') {
          final stickerId =
              (message.payload['stickerId'] ?? 'shocked_fox').toString();
          content = CompanionStickerArt(stickerId: stickerId, size: 98);
        } else {
          final effectiveStyle =
              isUser ? bubbleStyle.userBubble : bubbleStyle.aiBubble;
          final look = TavernStyledBubbleContainer.resolveTextLook(
            style: effectiveStyle,
            companionMode: true,
            isUser: isUser,
            accentColor: accent,
            tokens: tokens,
          );
          content = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: TavernStyledBubbleContainer(
              style: effectiveStyle,
              isUser: isUser,
              accentColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              child: Text(
                message.content,
                style: TextStyle(
                  fontSize: 14.8,
                  height: 1.4,
                  fontWeight: FontWeight.w500,
                  color: look.textColorOverride ??
                      (isUser ? Colors.white : tokens.primaryText),
                  shadows: look.textShadows,
                ),
              ),
            ),
          );
        }

        final replyTo = message.replyTo;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            mainAxisAlignment:
                isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isUser) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: TavernUserAvatar(
                    source: member?.portraitUrl,
                    fallbackText: speakerName,
                    accentColor: accent,
                    radius: 17,
                    enableDynamicMedia: false,
                    useDefaultUserAvatarFallback: false,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Column(
                  crossAxisAlignment:
                      isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isUser)
                      Padding(
                        padding: const EdgeInsets.only(left: 2, bottom: 3),
                        child: Text(
                          speakerName,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                    if (replyTo != null &&
                        (replyTo['content']?.toString().trim().isNotEmpty ?? false))
                      Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        constraints: BoxConstraints(maxWidth: maxW),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.surfaceGlass,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '引用 ${replyTo['speakerName'] ?? ''}：${replyTo['content']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                    GestureDetector(
                      onLongPress: onLongPress,
                      child: content,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
