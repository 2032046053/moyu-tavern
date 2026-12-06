import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';
import 'rich_rp_text.dart';
import 'status_bar_card.dart';

/// 单条聊天消息组件
/// - 自动适配「沉浸小说模式」与「现代气泡模式」
/// - 最新 AI 回复支持左右滑动（Swipe）切换分支
/// - 长按弹出磨砂快捷菜单（复制 / 编辑 / 重生成 / 删除）
class ChatMessageItem extends StatelessWidget {
  const ChatMessageItem({
    super.key,
    required this.message,
    required this.characterName,
    required this.accentColor,
    required this.isLatestAssistant,
    required this.prefs,
    required this.onSwipeBranch,
    required this.onRegenerate,
    required this.onEdit,
    required this.onDelete,
  });

  final ChatMessage message;
  final String characterName;
  final Color accentColor;
  final bool isLatestAssistant;
  final UiPreferences prefs;
  final ValueChanged<int> onSwipeBranch;
  final VoidCallback onRegenerate;
  final ValueChanged<String> onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == MessageRole.user;

    Widget content = prefs.readingMode == ReadingMode.immersive
        ? _buildImmersiveLayout(context, isUser)
        : _buildBubbleLayout(context, isUser);

    // 仅对最新一条非流式 AI 消息启用左右滑切换分支
    if (isLatestAssistant && !message.isStreaming) {
      content = GestureDetector(
        onHorizontalDragEnd: (details) {
          final vx = details.primaryVelocity ?? 0;
          if (vx.abs() < 180) return;
          if (vx < 0) {
            // 向左滑：下一分支；若已在最后一分支则直接生成新分支
            if (message.activeBranchIndex < message.branchCount - 1) {
              HapticFeedback.selectionClick();
              onSwipeBranch(1);
            } else {
              HapticFeedback.lightImpact();
              onRegenerate();
            }
          } else if (vx > 0 && message.activeBranchIndex > 0) {
            // 向右滑：上一分支
            HapticFeedback.selectionClick();
            onSwipeBranch(-1);
          }
        },
        onLongPress: () => _showActionSheet(context),
        child: content,
      );
    } else {
      content = GestureDetector(
        onLongPress: () => _showActionSheet(context),
        child: content,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: content,
    );
  }

  /// 模式 A：沉浸小说阅读排版（全宽毛玻璃轻卡片）
  Widget _buildImmersiveLayout(BuildContext context, bool isUser) {
    final tokens = context.tavernTokens;

    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.80,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
            decoration: BoxDecoration(
              color: tokens.userBubbleBg,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(18),
                topRight: Radius.circular(18),
                bottomLeft: Radius.circular(18),
                bottomRight: Radius.circular(5),
              ),
              border: Border.all(
                color: Colors.white.withOpacityCompat(0.16),
              ),
            ),
            child: RichRpText(
              text: message.content,
              fontSize: prefs.fontSize,
              lineHeight: prefs.lineHeight,
              isStreaming: false,
              isUserMessage: true,
            ),
          ),
        ),
      );
    }

    return GlassSurface(
      blur: prefs.glassBlur,
      color: tokens.aiBubbleBg,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accentColor,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                characterName,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: accentColor,
                  letterSpacing: 0.4,
                ),
              ),
              const Spacer(),
              if (isLatestAssistant && !message.isStreaming)
                _BranchIndicator(
                  activeIndex: message.activeBranchIndex,
                  total: message.branchCount,
                  onPrev: () => onSwipeBranch(-1),
                  onNext: () {
                    if (message.activeBranchIndex < message.branchCount - 1) {
                      onSwipeBranch(1);
                    } else {
                      onRegenerate();
                    }
                  },
                ),
            ],
          ),
          const SizedBox(height: 9),
          RichRpText(
            text: message.content,
            fontSize: prefs.fontSize,
            lineHeight: prefs.lineHeight,
            isStreaming: message.isStreaming,
          ),
          if (message.statusData != null && !message.isStreaming)
            StatusBarCard(
              status: message.statusData!,
              accentColor: accentColor,
              blur: prefs.glassBlur,
            ),
        ],
      ),
    );
  }

  /// 模式 B：现代气泡对话排版
  Widget _buildBubbleLayout(BuildContext context, bool isUser) {
    final tokens = context.tavernTokens;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.78;

    return Row(
      mainAxisAlignment:
          isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!isUser) ...[
          CircleAvatar(
            radius: 17,
            backgroundColor: accentColor.withOpacityCompat(0.24),
            child: Text(
              characterName.characters.first,
              style: TextStyle(
                color: accentColor,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ),
          const SizedBox(width: 9),
        ],
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment:
                isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              GlassSurface(
                blur: isUser ? 6 : prefs.glassBlur,
                color: isUser ? tokens.userBubbleBg : tokens.aiBubbleBg,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(18),
                  topRight: const Radius.circular(18),
                  bottomLeft: Radius.circular(isUser ? 18 : 5),
                  bottomRight: Radius.circular(isUser ? 5 : 18),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    RichRpText(
                      text: message.content,
                      fontSize: prefs.fontSize,
                      lineHeight: prefs.lineHeight,
                      isStreaming: message.isStreaming,
                      isUserMessage: isUser,
                    ),
                    if (!isUser &&
                        message.statusData != null &&
                        !message.isStreaming)
                      StatusBarCard(
                        status: message.statusData!,
                        accentColor: accentColor,
                        blur: prefs.glassBlur,
                      ),
                  ],
                ),
              ),
              if (isLatestAssistant && !message.isStreaming)
                Padding(
                  padding: const EdgeInsets.only(top: 5, left: 4),
                  child: _BranchIndicator(
                    activeIndex: message.activeBranchIndex,
                    total: message.branchCount,
                    onPrev: () => onSwipeBranch(-1),
                    onNext: () {
                      if (message.activeBranchIndex < message.branchCount - 1) {
                        onSwipeBranch(1);
                      } else {
                        onRegenerate();
                      }
                    },
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  void _showActionSheet(BuildContext context) {
    HapticFeedback.mediumImpact();
    final tokens = context.tavernTokens;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: GlassSurface(
              blur: prefs.glassBlur + 4,
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.35),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  _ActionTile(
                    icon: Icons.copy_rounded,
                    label: '复制内容',
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: message.content));
                      Navigator.pop(sheetCtx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('已复制到剪贴板'),
                          duration: Duration(seconds: 1),
                        ),
                      );
                    },
                  ),
                  _ActionTile(
                    icon: Icons.edit_outlined,
                    label: '编辑消息',
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _showEditDialog(context);
                    },
                  ),
                  if (isLatestAssistant)
                    _ActionTile(
                      icon: Icons.refresh_rounded,
                      label: '重新生成一条新分支',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onRegenerate();
                      },
                    ),
                  _ActionTile(
                    icon: Icons.delete_outline_rounded,
                    label: '删除此消息',
                    isDanger: true,
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      onDelete();
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showEditDialog(BuildContext context) {
    final controller = TextEditingController(text: message.content);
    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          title: const Text('编辑消息'),
          content: TextField(
            controller: controller,
            maxLines: 7,
            minLines: 3,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                onEdit(controller.text);
                Navigator.pop(dialogCtx);
              },
              child: const Text('保存'),
            ),
          ],
        );
      },
    );
  }
}

class _BranchIndicator extends StatelessWidget {
  const _BranchIndicator({
    required this.activeIndex,
    required this.total,
    required this.onPrev,
    required this.onNext,
  });

  final int activeIndex;
  final int total;
  final VoidCallback onPrev;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: activeIndex > 0 ? onPrev : null,
          child: Icon(
            Icons.chevron_left_rounded,
            size: 18,
            color: activeIndex > 0
                ? tokens.secondaryText
                : tokens.secondaryText.withOpacityCompat(0.28),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '${activeIndex + 1} / $total',
            style: TextStyle(
              fontSize: 11,
              color: tokens.secondaryText,
            ),
          ),
        ),
        GestureDetector(
          onTap: onNext,
          child: Icon(
            activeIndex < total - 1
                ? Icons.chevron_right_rounded
                : Icons.add_rounded,
            size: 16,
            color: tokens.secondaryText,
          ),
        ),
      ],
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isDanger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isDanger;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final color = isDanger ? Colors.redAccent : tokens.primaryText;
    return ListTile(
      leading: Icon(icon, color: color, size: 20),
      title: Text(
        label,
        style: TextStyle(color: color, fontSize: 14.5),
      ),
      dense: true,
      onTap: onTap,
    );
  }
}
