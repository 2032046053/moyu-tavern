import 'dart:collection';
import 'package:flutter/material.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 酒馆专属 RP 富文本排版渲染器
/// - `*动作或旁白*`：斜体 + 柔和次级色
/// - `「对话」` / `“对话”`：高亮对话色 + 清晰字重
/// - 原生支持外部预设 / 角色卡常见的折叠块（默认收起，点击展开）：
///   `<details><summary>标题</summary>内容</details>`、
///   `<think>` / `<thinking>` / `<thought>` / `<cot>` / `<analysis>` /
///   `<memory>` / `<update>` / `<stat>` / `<ooc>` / `<小剧场>` / `<状态栏>` / `<思考>` / `<记忆>`
/// - 自动隐藏 `<!-- ... -->` 注释与流式未闭合标签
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

  static final RegExp _htmlCommentRe = RegExp(r'<!--[\s\S]*?-->');

  /// 清理 ST 美化正则生成的已闭合 `<style>`/`<script>`/`<svg>` 网页代码块
  static final RegExp _htmlNoiseBlockRe = RegExp(
    r'<(style|script|svg)\b[^>]*>[\s\S]*?</\1\s*>',
    caseSensitive: false,
  );
  /// 仅清理被旧版截断的未闭合样式头到下一个结构标签为止，绝不一路吞到文末正文
  static final RegExp _unclosedStyleBlockRe = RegExp(
    r'<(?:style|script)\b[^>]*>[\s\S]*?(?=<(?:details|summary|now_plot|content|story|text|正文)\b)',
    caseSensitive: false,
  );
  static final RegExp _htmlWrapperTagRe = RegExp(
    r'</?(?:div|span|section|article|header|footer|main|aside|nav|figure|figcaption|table|thead|tbody|tr|td|th|button|small|label|hr|img|now_plot|plot|content|story|body_text|main_text|正文)\b[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _emptyFenceRe = RegExp(
    r'(?:^|\n)[ \t]*```(?:html|css|js|javascript)?[ \t]*(?=\n|$)',
    caseSensitive: false,
  );
  static final RegExp _multiBlankLineRe = RegExp(r'\n{3,}');

  /// 匹配 `<details>...</details>` 或常见预设/角色卡折叠标签块
  static final RegExp _collapsibleBlockRe = RegExp(
    r'<details\b[^>]*>([\s\S]*?)</details>|'
    r'<(think|thinking|thought|draft|cot|analysis|reasoning|plan|planning|review|check|checklist|scratchpad|memory|summary|update|table_update|stat|status_block|ooc|note|小剧场|状态栏|思考|草稿|审查|记忆|内心|剧场)\b[^>]*>([\s\S]*?)</\2>',
    caseSensitive: false,
  );

  static final RegExp _summaryTagRe = RegExp(
    r'<summary\b[^>]*>([\s\S]*?)</summary>',
    caseSensitive: false,
  );

  static final RegExp _stripSimpleHtmlRe = RegExp(
    r'</?(?:div|p|br|span|b|i|strong|em|hr|ul|ol|li|pre|code|blockquote)\b[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _brTagRe = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _styleScriptOpenRe =
      RegExp(r'<(?:style|script)\b', caseSensitive: false);
  static final RegExp _openDetailsTagRe =
      RegExp(r'<details\b[^>]*>', caseSensitive: false);
  static final RegExp _closeDetailsTagRe =
      RegExp(r'</details\s*>', caseSensitive: false);
  static final RegExp _unclosedTailRe = RegExp(
    r'<(?:details|think|thinking|thought|draft|cot|analysis|reasoning|plan|planning|review|check|scratchpad|memory|update|stat|状态栏|小剧场|思考|草稿|审查|记忆)\b[^>]*$',
    caseSensitive: false,
  );

  // 非流式历史消息结构与正文分词 LRU 缓存：防止列表滚动或新消息流式刷屏时反复重跑大型正则
  static final LinkedHashMap<String, List<_RpSegment>> _segmentCache =
      LinkedHashMap<String, List<_RpSegment>>();
  static final LinkedHashMap<String, List<_ProseToken>> _proseTokenCache =
      LinkedHashMap<String, List<_ProseToken>>();
  static const int _maxSegmentCacheSize = 160;
  static const int _maxProseTokenCacheSize = 240;

  static String _friendlyTitleForTag(String tag) {
    return switch (tag.toLowerCase()) {
      'think' || 'thinking' || 'thought' || 'draft' || 'cot' || 'analysis' || 'reasoning' || 'plan' || 'planning' || 'review' || 'check' || 'checklist' || 'scratchpad' || '思考' || '草稿' || '审查' =>
        '思维链 · 推理过程',
      'memory' || '记忆' => '记忆摘要',
      'summary' => '剧情总结',
      'update' || 'table_update' || 'stat' || 'status_block' || '状态栏' =>
        '状态 / 变量记录',
      'ooc' || 'note' => '作者 / OOC 备注',
      '小剧场' || '剧场' => '附加小剧场',
      '内心' => '角色内心独白',
      _ => tag,
    };
  }

  static String _cleanInnerBlockText(String raw) {
    return raw
        .replaceAll(_brTagRe, '\n')
        .replaceAll(_stripSimpleHtmlRe, '')
        .trim();
  }

  List<_RpSegment> _parseSegmentsCached(String rawInput) {
    if (!isStreaming) {
      final cached = _segmentCache.remove(rawInput);
      if (cached != null) {
        _segmentCache[rawInput] = cached;
        return cached;
      }
    }
    final parsed = _parseSegments(rawInput);
    if (!isStreaming && rawInput.length <= 40000) {
      _segmentCache[rawInput] = parsed;
      while (_segmentCache.length > _maxSegmentCacheSize) {
        _segmentCache.remove(_segmentCache.keys.first);
      }
    }
    return parsed;
  }

  List<_RpSegment> _parseSegments(String rawInput) {
    var cleaned = rawInput
        .replaceAll(_htmlCommentRe, '')
        .replaceAll(_htmlNoiseBlockRe, '');
    if (_styleScriptOpenRe.hasMatch(cleaned)) {
      cleaned = cleaned.replaceAll(_unclosedStyleBlockRe, '');
    }
    cleaned = cleaned
        .replaceAll(_brTagRe, '\n')
        .replaceAll(_htmlWrapperTagRe, '')
        .replaceAll(_emptyFenceRe, '\n')
        .replaceAll(_multiBlankLineRe, '\n\n');
    // 清理未配对的孤立 </details> 标签
    final openDetails = _openDetailsTagRe.allMatches(cleaned).length;
    final closeDetails = _closeDetailsTagRe.allMatches(cleaned).length;
    if (closeDetails > openDetails) {
      for (var k = 0; k < closeDetails - openDetails; k++) {
        final pos = cleaned.toLowerCase().lastIndexOf('</details>');
        if (pos != -1) {
          cleaned = cleaned.substring(0, pos) +
              cleaned.substring(pos + '</details>'.length);
        }
      }
    }
    final segments = <_RpSegment>[];
    var cursor = 0;

    for (final m in _collapsibleBlockRe.allMatches(cleaned)) {
      if (m.start > cursor) {
        final prose = cleaned.substring(cursor, m.start).trim();
        if (prose.isNotEmpty) {
          segments.add(_RpSegment.prose(prose));
        }
      }

      if (m.group(1) != null) {
        // <details>...</details>
        var inner = m.group(1)!;
        var title = '折叠内容';
        final sumMatch = _summaryTagRe.firstMatch(inner);
        if (sumMatch != null) {
          final parsedTitle = _cleanInnerBlockText(sumMatch.group(1) ?? '');
          if (parsedTitle.isNotEmpty) {
            title = parsedTitle;
          }
          inner = inner.replaceFirst(_summaryTagRe, '');
        }
        final body = _cleanInnerBlockText(inner);
        if (body.isNotEmpty) {
          segments.add(_RpSegment.collapsible(title: title, body: body));
        }
      } else if (m.group(2) != null && m.group(3) != null) {
        final tag = m.group(2)!;
        final body = _cleanInnerBlockText(m.group(3)!);
        if (body.isNotEmpty) {
          segments.add(
            _RpSegment.collapsible(
              title: _friendlyTitleForTag(tag),
              body: body,
            ),
          );
        }
      }
      cursor = m.end;
    }

    if (cursor < cleaned.length) {
      var tail = cleaned.substring(cursor);
      // 流式输出时隐藏尾部尚未闭合的 <details / <thinking / <cot 等标签，避免闪烁
      if (isStreaming) {
        final unclosed = _unclosedTailRe.firstMatch(tail);
        if (unclosed != null) {
          tail = tail.substring(0, unclosed.start);
        }
      }
      final trimmedTail = tail.trim();
      if (trimmedTail.isNotEmpty) {
        segments.add(_RpSegment.prose(trimmedTail));
      }
    }

    return segments;
  }

  List<_ProseToken> _tokenizeProseCached(String prose) {
    if (!isStreaming) {
      final cached = _proseTokenCache.remove(prose);
      if (cached != null) {
        _proseTokenCache[prose] = cached;
        return cached;
      }
    }
    final tokens = <_ProseToken>[];
    var cursor = 0;
    for (final match in _tokenPattern.allMatches(prose)) {
      if (match.start > cursor) {
        tokens.add(_ProseToken(prose.substring(cursor, match.start), 0));
      }
      final segment = match.group(0)!;
      if (segment.startsWith('*') &&
          segment.endsWith('*') &&
          segment.length > 2) {
        tokens.add(_ProseToken(segment.substring(1, segment.length - 1), 1));
      } else {
        tokens.add(_ProseToken(segment, 2));
      }
      cursor = match.end;
    }
    if (cursor < prose.length) {
      tokens.add(_ProseToken(prose.substring(cursor), 0));
    }
    if (!isStreaming && prose.length <= 24000) {
      _proseTokenCache[prose] = tokens;
      while (_proseTokenCache.length > _maxProseTokenCacheSize) {
        _proseTokenCache.remove(_proseTokenCache.keys.first);
      }
    }
    return tokens;
  }

  Widget _buildProseRichText(
    BuildContext context,
    String prose, {
    required bool showStreamingCursor,
  }) {
    final tokens = context.tavernTokens;
    final baseStyle = TextStyle(
      fontSize: fontSize,
      height: lineHeight,
      color: isUserMessage ? Colors.white : tokens.primaryText,
      letterSpacing: 0.25,
    );
    final narrationStyle = TextStyle(
      fontStyle: FontStyle.italic,
      color: isUserMessage
          ? Colors.white.withOpacityCompat(0.84)
          : tokens.narrationText,
    );
    final dialogueStyle = TextStyle(
      fontWeight: FontWeight.w500,
      color: isUserMessage ? Colors.white : tokens.dialogueAccent,
    );

    final parsedTokens = _tokenizeProseCached(prose);
    final spans = <InlineSpan>[
      for (final tok in parsedTokens)
        if (tok.kind == 1)
          TextSpan(text: tok.text, style: narrationStyle)
        else if (tok.kind == 2)
          TextSpan(text: tok.text, style: dialogueStyle)
        else
          TextSpan(text: tok.text),
    ];

    if (showStreamingCursor) {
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

    // 用户消息或不含任何标签的纯正文走快速路径，零额外开销
    if (isUserMessage || !text.contains('<')) {
      return _buildProseRichText(
        context,
        text,
        showStreamingCursor: isStreaming,
      );
    }

    final segments = _parseSegmentsCached(text);
    if (segments.isEmpty) {
      if (isStreaming) {
        return Text(
          '正在构思回复…',
          style: baseStyle.copyWith(
            color: tokens.secondaryText,
            fontStyle: FontStyle.italic,
          ),
        );
      }
      return _buildProseRichText(
        context,
        text,
        showStreamingCursor: false,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < segments.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          if (segments[i].isCollapsible)
            _CollapsibleRpBlock(
              title: segments[i].title!,
              body: segments[i].content,
              fontSize: (fontSize - 2.0).clamp(11.5, 15.0),
            )
          else
            _buildProseRichText(
              context,
              segments[i].content,
              showStreamingCursor: isStreaming && i == segments.length - 1,
            ),
        ],
      ],
    );
  }
}

class _ProseToken {
  const _ProseToken(this.text, this.kind);
  final String text;
  /// 0 = 普通正文, 1 = *旁白动作*, 2 = 「对话」/“对话”
  final int kind;
}

class _RpSegment {
  const _RpSegment._({
    required this.isCollapsible,
    required this.content,
    this.title,
  });

  factory _RpSegment.prose(String text) => _RpSegment._(
        isCollapsible: false,
        content: text,
      );

  factory _RpSegment.collapsible({
    required String title,
    required String body,
  }) =>
      _RpSegment._(
        isCollapsible: true,
        title: title,
        content: body,
      );

  final bool isCollapsible;
  final String content;
  final String? title;
}

/// 预设 / 角色卡内嵌折叠块卡片（默认收起，避免长思维链、状态表或小剧场刷屏）
class _CollapsibleRpBlock extends StatefulWidget {
  const _CollapsibleRpBlock({
    required this.title,
    required this.body,
    required this.fontSize,
  });

  final String title;
  final String body;
  final double fontSize;

  @override
  State<_CollapsibleRpBlock> createState() => _CollapsibleRpBlockState();
}

class _CollapsibleRpBlockState extends State<_CollapsibleRpBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDesktop = isDesktopTavernLayout(context);
    return GestureDetector(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: isDesktop ? 13 : 11,
          vertical: isDesktop ? 9 : 7.5,
        ),
        decoration: BoxDecoration(
          color: tokens.isDark
              ? Colors.black.withOpacityCompat(0.24)
              : tokens.scaffoldBg.withOpacityCompat(0.85),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: tokens.accent.withOpacityCompat(0.24),
            width: 0.85,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: isDesktop ? 14.5 : 13,
                  color: tokens.accent,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isDesktop ? 13.2 : 12.2,
                      fontWeight: FontWeight.w600,
                      color: tokens.secondaryText,
                    ),
                  ),
                ),
                Text(
                  _expanded ? '收起' : '展开',
                  style: TextStyle(
                    fontSize: isDesktop ? 12.4 : 11.4,
                    color: tokens.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: tokens.accent,
                ),
              ],
            ),
            AnimatedCrossFade(
              duration: const Duration(milliseconds: 200),
              crossFadeState: _expanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              firstChild: const SizedBox.shrink(),
              secondChild: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(
                  widget.body,
                  style: TextStyle(
                    fontSize: widget.fontSize,
                    height: 1.5,
                    color: tokens.narrationText,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
