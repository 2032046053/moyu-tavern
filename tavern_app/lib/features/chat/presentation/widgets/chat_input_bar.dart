import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/audio/voice_service.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 底部悬浮毛玻璃胶囊输入栏（支持文字 RP 快捷符号 + 语音录制发送双模式）
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.isGenerating,
    required this.accentColor,
    required this.blur,
    required this.onSend,
    required this.onSendVoice,
    required this.onStop,
  });

  final bool isGenerating;
  final Color accentColor;
  final double blur;
  final ValueChanged<String> onSend;
  final void Function(int durationSec, String? filePath) onSendVoice;
  final VoidCallback onStop;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _showQuickSymbols = true;
  bool _isVoiceMode = false;

  bool _isRecording = false;
  bool _cancelOnRelease = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;

  @override
  void dispose() {
    _recordTimer?.cancel();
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

  Future<void> _beginRecording() async {
    if (_isRecording || widget.isGenerating) return;
    HapticFeedback.mediumImpact();
    final ok = await VoiceService.instance.startRecording();
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请先授予麦克风录音权限后再试')),
        );
      }
      return;
    }

    setState(() {
      _isRecording = true;
      _cancelOnRelease = false;
      _recordSeconds = 0;
    });

    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _recordSeconds++);
      if (_recordSeconds >= 60) {
        _finishRecording(cancelled: false);
      }
    });
  }

  Future<void> _finishRecording({required bool cancelled}) async {
    if (!_isRecording) return;
    _recordTimer?.cancel();
    _recordTimer = null;

    final elapsed = _recordSeconds < 1 ? 1 : _recordSeconds;
    setState(() {
      _isRecording = false;
      _cancelOnRelease = false;
    });

    if (cancelled) {
      await VoiceService.instance.cancelRecording();
      return;
    }

    HapticFeedback.lightImpact();
    final path = await VoiceService.instance.stopRecording();
    widget.onSendVoice(elapsed, path);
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
            // 录音中实时声波状态横条
            if (_isRecording)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: GlassSurface(
                  blur: widget.blur + 4,
                  color: _cancelOnRelease
                      ? Colors.redAccent.withOpacityCompat(0.88)
                      : tokens.surfaceElevated,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _cancelOnRelease
                            ? Icons.delete_forever_rounded
                            : Icons.graphic_eq_rounded,
                        color: _cancelOnRelease
                            ? Colors.white
                            : widget.accentColor,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _cancelOnRelease
                              ? '松开手指，取消发送'
                              : '正在录音 00:${_recordSeconds.toString().padLeft(2, '0')} · 上滑取消',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _cancelOnRelease
                                ? Colors.white
                                : tokens.primaryText,
                          ),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => _finishRecording(cancelled: true),
                        child: Text(
                          '取消',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: _cancelOnRelease
                                ? Colors.white
                                : Colors.redAccent,
                          ),
                        ),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: widget.accentColor,
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => _finishRecording(cancelled: false),
                        child: const Text(
                          '发送语音',
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // 快捷符号栏（仅键盘模式展示）
            if (!_isVoiceMode)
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

            // 主悬浮胶囊栏
            GlassSurface(
              blur: widget.blur,
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(26),
              padding: const EdgeInsets.fromLTRB(6, 5, 6, 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // 左侧：语音 / 键盘模式切换按钮
                  IconButton(
                    key: const Key('toggle_voice_input_mode'),
                    icon: Icon(
                      _isVoiceMode
                          ? Icons.keyboard_alt_outlined
                          : Icons.mic_none_rounded,
                      size: 21,
                      color: _isVoiceMode
                          ? widget.accentColor
                          : tokens.primaryText,
                    ),
                    tooltip: _isVoiceMode ? '切换键盘输入' : '切换语音发送',
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      setState(() => _isVoiceMode = !_isVoiceMode);
                    },
                  ),

                  // 中间：按住说话胶囊 或 文本输入框
                  Expanded(
                    child: _isVoiceMode
                        ? GestureDetector(
                            key: const Key('hold_to_talk_button'),
                            onTap: () {
                              if (_isRecording) {
                                _finishRecording(cancelled: false);
                              } else {
                                _beginRecording();
                              }
                            },
                            onLongPressStart: (_) => _beginRecording(),
                            onLongPressMoveUpdate: (details) {
                              final shouldCancel =
                                  details.localOffsetFromOrigin.dy < -45;
                              if (shouldCancel != _cancelOnRelease) {
                                setState(
                                  () => _cancelOnRelease = shouldCancel,
                                );
                              }
                            },
                            onLongPressEnd: (_) => _finishRecording(
                              cancelled: _cancelOnRelease,
                            ),
                            child: Container(
                              height: 40,
                              margin: const EdgeInsets.symmetric(vertical: 1),
                              decoration: BoxDecoration(
                                color: _isRecording
                                    ? widget.accentColor.withOpacityCompat(0.24)
                                    : tokens.primaryText
                                        .withOpacityCompat(0.07),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: _isRecording
                                      ? widget.accentColor
                                      : tokens.glassBorder,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _isRecording
                                        ? Icons.graphic_eq_rounded
                                        : Icons.mic_rounded,
                                    size: 18,
                                    color: _isRecording
                                        ? widget.accentColor
                                        : tokens.primaryText,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _isRecording
                                        ? '松开 立即发送语音'
                                        : '按住说话 / 点击录音',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: _isRecording
                                          ? widget.accentColor
                                          : tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : TextField(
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
                              hintText: '输入动作或对话，或点左侧发语音…',
                              hintStyle: TextStyle(
                                color: tokens.secondaryText
                                    .withOpacityCompat(0.72),
                                fontSize: 14,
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

                  const SizedBox(width: 4),

                  // 快捷符号展开按钮（键盘模式下）
                  if (!_isVoiceMode && !_showQuickSymbols)
                    IconButton(
                      icon: Icon(
                        Icons.auto_fix_high_rounded,
                        size: 19,
                        color: tokens.secondaryText,
                      ),
                      onPressed: () =>
                          setState(() => _showQuickSymbols = true),
                    ),

                  // 发送 / 停止按钮
                  if (!_isVoiceMode || widget.isGenerating)
                    GestureDetector(
                      onTap:
                          widget.isGenerating ? widget.onStop : _handleSubmit,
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
