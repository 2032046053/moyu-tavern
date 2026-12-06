import 'package:flutter/material.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 底部悬浮毛玻璃胶囊输入栏
/// - 支持可收起的 RP 快捷符号条（*动作* / 「对话」 / ((OOC))，光标自动定位到中间）
/// - 发送与中断生成按钮无缝切换
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.isGenerating,
    required this.accentColor,
    required this.blur,
    required this.onSend,
    required this.onStop,
  });

  final bool isGenerating;
  final Color accentColor;
  final double blur;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _showQuickSymbols = true;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _insertWrapper(String prefix, String suffix) {
    final value = _controller.value;
    final text = value.text;
    final selection = value.selection;

    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final selected = text.substring(start, end);

    final newText =
        '${text.substring(0, start)}$prefix$selected$suffix${text.substring(end)}';
    final cursorOffset = start + prefix.length + selected.length;

    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: cursorOffset),
    );
    _focusNode.requestFocus();
  }

  void _handleSubmit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    widget.onSend(text);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 快捷符号栏
            AnimatedCrossFade(
              duration: const Duration(milliseconds: 180),
              crossFadeState: _showQuickSymbols
                  ? CrossFadeState.showFirst
                  : CrossFadeState.showSecond,
              firstChild: Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Row(
                  children: [
                    _QuickSymbolChip(
                      label: '*动作*',
                      onTap: () => _insertWrapper('*', '*'),
                    ),
                    const SizedBox(width: 7),
                    _QuickSymbolChip(
                      label: '「对话」',
                      onTap: () => _insertWrapper('「', '」'),
                    ),
                    const SizedBox(width: 7),
                    _QuickSymbolChip(
                      label: '((OOC))',
                      onTap: () => _insertWrapper('((', '))'),
                    ),
                    const Spacer(),
                    GestureDetector(
                      onTap: () => setState(() => _showQuickSymbols = false),
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              secondChild: const SizedBox.shrink(),
            ),

            // 悬浮毛玻璃胶囊输入框
            GlassSurface(
              blur: widget.blur,
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(26),
              padding: const EdgeInsets.fromLTRB(8, 5, 6, 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    icon: Icon(
                      _showQuickSymbols
                          ? Icons.auto_fix_high_rounded
                          : Icons.add_circle_outline_rounded,
                      size: 20,
                      color: tokens.secondaryText,
                    ),
                    tooltip: '切换快捷符号条',
                    onPressed: () =>
                        setState(() => _showQuickSymbols = !_showQuickSymbols),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.newline,
                      style: TextStyle(
                        fontSize: 15,
                        color: tokens.primaryText,
                        height: 1.4,
                      ),
                      decoration: InputDecoration(
                        hintText: '输入你的动作或对话…',
                        hintStyle: TextStyle(
                          color: tokens.secondaryText.withOpacityCompat(0.72),
                          fontSize: 14.5,
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 2,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // 发送 / 停止生成按钮
                  GestureDetector(
                    onTap: widget.isGenerating ? widget.onStop : _handleSubmit,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.isGenerating
                            ? Colors.redAccent.withOpacityCompat(0.88)
                            : widget.accentColor,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        widget.isGenerating
                            ? Icons.stop_rounded
                            : Icons.arrow_upward_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickSymbolChip extends StatelessWidget {
  const _QuickSymbolChip({
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GestureDetector(
      onTap: onTap,
      child: GlassSurface(
        blur: 10,
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: tokens.primaryText.withOpacityCompat(0.9),
          ),
        ),
      ),
    );
  }
}
