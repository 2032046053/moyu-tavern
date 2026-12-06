import 'package:flutter/material.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 酒馆专属 RP 富文本排版渲染器
/// - `*动作或旁白*`：斜体 + 柔和次级色
/// - `「对话」` / `“对话”`：高亮对话色 + 清晰字重
/// - 支持流式输出末尾光标呼吸点
class RichRpText extends StatelessWidget {
  const RichRpText({
    super.key,
    required this.text,
    required this.fontSize,
    required this.lineHeight,
    required this.isStreaming,
    this.isUserMessage = false,
  });

  final String text;
  final double fontSize;
  final double lineHeight;
  final bool isStreaming;
  final bool isUserMessage;

  static final RegExp _tokenPattern = RegExp(
    r'(\*[^*\n]+\*|「[^」]+」|“[^”]+”)',
  );

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    final baseStyle = TextStyle(
      fontSize: fontSize,
      height: lineHeight,
      color: isUserMessage ? Colors.white : tokens.primaryText,
      letterSpacing: 0.25,
    );

    if (text.isEmpty && isStreaming) {
      return Text(
        '正在构思回复…',
        style: baseStyle.copyWith(
          color: tokens.secondaryText,
          fontStyle: FontStyle.italic,
        ),
      );
    }

    final spans = <InlineSpan>[];
    var cursor = 0;

    for (final match in _tokenPattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final segment = match.group(0)!;
      if (segment.startsWith('*') && segment.endsWith('*') && segment.length > 2) {
        spans.add(
          TextSpan(
            text: segment.substring(1, segment.length - 1),
            style: TextStyle(
              fontStyle: FontStyle.italic,
              color: isUserMessage
                  ? Colors.white.withOpacityCompat(0.84)
                  : tokens.narrationText,
            ),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: segment,
            style: TextStyle(
              fontWeight: FontWeight.w500,
              color: isUserMessage ? Colors.white : tokens.dialogueAccent,
            ),
          ),
        );
      }
      cursor = match.end;
    }

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    if (isStreaming) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.only(left: 4),
            child: SizedBox(
              width: 7,
              height: 14,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return RichText(
      text: TextSpan(style: baseStyle, children: spans),
    );
  }
}
