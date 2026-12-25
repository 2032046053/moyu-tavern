import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 预设自带互动选项卡中的单条选项
@immutable
class PresetChoiceItem {
  const PresetChoiceItem({
    required this.text,
    this.emoji = '',
    this.label = '',
  });

  final String text;
  final String emoji;
  final String label;
}

/// 预设自带互动选项卡区块（如「小此为你准备了几个选项哦~」或「剧情行动选项」）
@immutable
class PresetChoiceBlock {
  const PresetChoiceBlock({
    required this.title,
    required this.items,
  });

  final String title;
  final List<PresetChoiceItem> items;
}

/// 从 AI 回复中提取互动选项卡后的解析结果
@immutable
class PresetChoiceParseResult {
  const PresetChoiceParseResult({
    required this.cleanText,
    required this.blocks,
    this.hasPendingChoiceBlock = false,
  });

  final String cleanText;
  final List<PresetChoiceBlock> blocks;
  final bool hasPendingChoiceBlock;
}

/// 解析与剥离 `<moyu_choices>` 及原始预设选项标签（`<options>` / `<choices>` / `<剧情选项>` 等）
class PresetChoiceParser {
  static final RegExp _moyuChoicesRe = RegExp(
    r'<moyu_choices\b[^>]*>([\s\S]*?)</moyu_choices\s*>',
    caseSensitive: false,
  );

  static final RegExp _rawChoiceXmlRe = RegExp(
    r'<(options|option_box|option_list|option_card|choices|choice_box|choice_list|choice_card|'
    r'branches|next_options|next_actions|suggestions|quick_replies|actions|selections|'
    r'选项|选项卡|剧情选项|行动选项|分支选项|推荐选项|快速选项|互动选项|小此选项|快捷选项|行动建议)'
    r'(\s+[^>]*)?>([\s\S]*?)</\1\s*>',
    caseSensitive: false,
  );

  static final RegExp _rawChoiceFenceRe = RegExp(
    r'(?:^|\n)[ \t]*```(?:options|choices|选项|剧情选项|行动选项|分支选项)[ \t]*\r?\n([\s\S]*?)\r?\n[ \t]*```[ \t]*(?=\n|$)',
    caseSensitive: false,
  );

  static final RegExp _rawConsecutiveOptionTagsRe = RegExp(
    r'(?:<[ \t]*(?:option|choice|opt|选项)\b[^>]*>[\s\S]*?</(?:option|choice|opt|选项)\s*>\s*){2,}',
    caseSensitive: false,
  );

  static final RegExp _detailsBlockRe = RegExp(
    r'<details\b[^>]*>([\s\S]*?)</details\s*>',
    caseSensitive: false,
  );

  static final RegExp _summaryTagRe = RegExp(
    r'<summary\b[^>]*>([\s\S]*?)</summary\s*>',
    caseSensitive: false,
  );

  static final RegExp _choiceSummaryHintRe = RegExp(
    r'(?:为你准备了几个选项|剧情选项|行动选项|分支选项|推荐选项|快速选项|互动选项|小此选项|选项卡片|快捷选项|options?|choices?)',
    caseSensitive: false,
  );

  static final RegExp _foldSummaryExcludeRe = RegExp(
    r'(?:思维|思考|推理|草稿|审查|摘要|总结|记忆|档案|记录|日志|think|draft|cot|summary|memory|archive)',
    caseSensitive: false,
  );

  static final RegExp _unclosedChoiceTailRe = RegExp(
    r'<(moyu_choices|options|option_box|option_list|option_card|choices|choice_box|choice_list|choice_card|'
    r'branches|next_options|next_actions|suggestions|quick_replies|'
    r'选项|选项卡|剧情选项|行动选项|分支选项|推荐选项|快速选项|互动选项|小此选项|快捷选项|行动建议)(?=[\s/>]|$)[\s\S]*$',
    caseSensitive: false,
  );

  static final RegExp _subTagRe = RegExp(
    r'<(option|choice|opt|item|branch|action|suggestion|button|li|选项|行动)\b[^>]*>([\s\S]*?)</\1\s*>',
    caseSensitive: false,
  );

  static final RegExp _titleAttrRe = RegExp(
    r'''\btitle\s*=\s*["']([^"']{1,48})["']''',
    caseSensitive: false,
  );

  static final RegExp _anyHtmlTagRe = RegExp(r'</?[A-Za-z][^>]*>');
  static final RegExp _brTagRe = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _multiBlankRe = RegExp(r'\n{3,}');

  static final RegExp _leadingEmojiRe = RegExp(
    r'^((?:[\u{1F1E6}-\u{1F1FF}]{2}|[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}][\uFE0E\uFE0F]?(?:[\u{1F3FB}-\u{1F3FF}])?(?:\u200D[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}][\uFE0E\uFE0F]?)*))\s*',
    unicode: true,
  );

  static final RegExp _listPrefixRe = RegExp(
    r'^(?:'
    r'[-*•·▸▹►➤→]\s+|'
    r'\d{1,2}\s*[.、)）:：]\s*|'
    r'[（(]\d{1,2}[)）]\s*|'
    r'[\[(【](?:选项|分支|行动)?\s*[0-9一二三四五六七八九十A-Za-z]{1,2}[\])】]\s*[:：]?\s*|'
    r'[①②③④⑤⑥⑦⑧⑨⑩]\s*|'
    r'(?:选项|分支|行动|Option|Choice)\s*[0-9一二三四五六七八九十A-Za-z]{1,2}\s*[:：.、]\s*|'
    r'[A-Da-d][.、)）]\s+'
    r')',
    caseSensitive: false,
  );

  static final RegExp _labelPrefixRe = RegExp(
    r'^(?:[\[(【]([^\]\)】]{1,10})[\])】]|\*\*([^*\n]{1,10})\*\*\s*[:：]?)\s*(.+)$',
  );

  static final RegExp _headerLineRe = RegExp(
    r'^(?:#{1,4}\s*)?(?:[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}✨✦★☆]+\s*)?'
    r'(?:【)?([^\n]{2,34}(?:选项|分支|行动|建议|选择|为你准备)[^\n]{0,12})(?:】)?[：:~～!！]*$',
    unicode: true,
  );

  static final RegExp _separatorOnlyRe = RegExp(r'^[-=*_~—–·•\s]{2,}$');

  static String _cleanTitle(String raw) {
    var out = raw.replaceAll(_anyHtmlTagRe, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    out = out.replaceAll(RegExp(r'^[✨✦★☆◆◇•·【】\[\]：:\s]+|[✨✦★☆◆◇•·【】\[\]：:\s]+$'), '');
    if (out.isEmpty || out.length > 48) return '';
    return out;
  }

  static PresetChoiceItem? _parseSingleItem(String rawLine) {
    var s = rawLine
        .replaceAll(_brTagRe, ' ')
        .replaceAll(_anyHtmlTagRe, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (s.length < 2 || _separatorOnlyRe.hasMatch(s)) return null;

    var emoji = '';
    final em1 = _leadingEmojiRe.firstMatch(s);
    if (em1 != null) {
      emoji = (em1.group(1) ?? '').trim();
      s = s.substring(em1.end).trim();
    }
    s = s.replaceFirst(_listPrefixRe, '').trim();
    if (emoji.isEmpty) {
      final em2 = _leadingEmojiRe.firstMatch(s);
      if (em2 != null) {
        emoji = (em2.group(1) ?? '').trim();
        s = s.substring(em2.end).trim();
      }
    }
    if (s.length > 4 &&
        ((s.startsWith('**') && s.endsWith('**')) ||
            (s.startsWith('`') && s.endsWith('`')))) {
      s = s.replaceAll(RegExp(r'^[*`]+|[*`]+$'), '').trim();
    }
    var label = '';
    final lm = _labelPrefixRe.firstMatch(s);
    if (lm != null) {
      final cand = (lm.group(1) ?? lm.group(2) ?? '').trim();
      final rest = (lm.group(3) ?? '').trim();
      if (cand.isNotEmpty && rest.length >= 2) {
        label = cand.length > 12 ? cand.substring(0, 12) : cand;
        s = rest;
      }
    }
    if (s.length < 2) return null;
    return PresetChoiceItem(
      text: s.length > 400 ? s.substring(0, 400) : s,
      emoji: emoji,
      label: label,
    );
  }

  static ({String title, List<PresetChoiceItem> items}) _parseBody(String rawBody) {
    final trimmed = rawBody.trim();
    if (trimmed.isEmpty) {
      return (title: '', items: const <PresetChoiceItem>[]);
    }

    var title = '';
    final items = <PresetChoiceItem>[];

    // 1. JSON 兼容
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = jsonDecode(trimmed);
        List<dynamic>? rawList;
        if (decoded is List) {
          rawList = decoded;
        } else if (decoded is Map) {
          title = _cleanTitle((decoded['title'] ?? '').toString());
          for (final k in const ['items', 'options', 'choices']) {
            if (decoded[k] is List) {
              rawList = decoded[k] as List<dynamic>;
              break;
            }
          }
        }
        if (rawList != null) {
          for (final entry in rawList.take(12)) {
            if (entry is String) {
              final parsed = _parseSingleItem(entry);
              if (parsed != null) items.add(parsed);
            } else if (entry is Map) {
              final rawTxt = (entry['text'] ??
                      entry['content'] ??
                      entry['label'] ??
                      '')
                  .toString()
                  .trim();
              final parsed = _parseSingleItem(rawTxt);
              if (parsed != null) {
                final e = (entry['emoji'] ?? '').toString().trim();
                final l = (entry['label'] ?? entry['style'] ?? '').toString().trim();
                items.add(
                  PresetChoiceItem(
                    text: parsed.text,
                    emoji: parsed.emoji.isNotEmpty ? parsed.emoji : e,
                    label: parsed.label.isNotEmpty ? parsed.label : l,
                  ),
                );
              }
            }
          }
          if (items.isNotEmpty) {
            return (title: title, items: items);
          }
        }
      } catch (_) {
        // 回退至常规行解析
      }
    }

    // 2. 子标签解析
    final subMatches = _subTagRe.allMatches(trimmed).toList();
    if (subMatches.isNotEmpty) {
      for (final m in subMatches.take(12)) {
        final parsed = _parseSingleItem(m.group(2) ?? '');
        if (parsed != null) items.add(parsed);
      }
      if (items.isNotEmpty) {
        return (title: title, items: items);
      }
    }

    // 3. 逐行或单行竖线解析
    var lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.length == 1 && (lines.first.contains('|') || lines.first.contains('｜'))) {
      final parts = lines.first
          .split(RegExp(r'[|｜]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.length >= 2 && parts.length <= 10 && parts.every((p) => p.length >= 2)) {
        lines = parts;
      }
    }

    if (lines.length >= 3) {
      final first = lines.first;
      final hm = _headerLineRe.firstMatch(first);
      if (hm != null && !_listPrefixRe.hasMatch(first)) {
        final cand = _cleanTitle(hm.group(1) ?? '');
        if (cand.isNotEmpty) {
          title = cand;
          lines = lines.sublist(1);
        }
      }
    }

    for (final ln in lines) {
      if (items.length >= 12) break;
      final parsed = _parseSingleItem(ln);
      if (parsed != null) items.add(parsed);
    }
    return (title: title, items: items);
  }

  static PresetChoiceBlock? _parseMoyuJsonBlock(String innerJson) {
    try {
      final decoded = jsonDecode(innerJson.trim());
      if (decoded is! Map) return null;
      final rawTitle = _cleanTitle((decoded['title'] ?? '').toString());
      final rawItems = decoded['items'];
      if (rawItems is! List) return null;
      final items = <PresetChoiceItem>[];
      for (final raw in rawItems.take(12)) {
        if (raw is Map) {
          final txt = (raw['text'] ?? '').toString().trim();
          if (txt.isEmpty) continue;
          items.add(
            PresetChoiceItem(
              text: txt,
              emoji: (raw['emoji'] ?? '').toString().trim(),
              label: (raw['label'] ?? '').toString().trim(),
            ),
          );
        } else if (raw is String && raw.trim().isNotEmpty) {
          final parsed = _parseSingleItem(raw);
          if (parsed != null) items.add(parsed);
        }
      }
      if (items.isEmpty) return null;
      return PresetChoiceBlock(
        title: rawTitle.isNotEmpty ? rawTitle : '剧情行动选项',
        items: items,
      );
    } catch (_) {
      final fallback = _parseBody(innerJson);
      if (fallback.items.isEmpty) return null;
      return PresetChoiceBlock(
        title: fallback.title.isNotEmpty ? fallback.title : '剧情行动选项',
        items: fallback.items,
      );
    }
  }

  /// 提取消息中的全部预设互动选项卡，并返回剥离选项卡标签后的纯净正文。
  static PresetChoiceParseResult extract(
    String rawText, {
    bool isStreaming = false,
  }) {
    if (rawText.isEmpty || (!rawText.contains('<') && !rawText.contains('```'))) {
      return PresetChoiceParseResult(
        cleanText: rawText,
        blocks: const <PresetChoiceBlock>[],
      );
    }

    final blocks = <PresetChoiceBlock>[];
    var work = rawText;

    // 1. 优先提取标准 <moyu_choices> 协议块
    work = work.replaceAllMapped(_moyuChoicesRe, (m) {
      final parsed = _parseMoyuJsonBlock(m.group(1) ?? '');
      if (parsed != null) {
        blocks.add(parsed);
        return '';
      }
      return '';
    });

    // 2. 兜底识别未经过后端正则的原始 XML 选项容器标签
    work = work.replaceAllMapped(_rawChoiceXmlRe, (m) {
      final tagName = (m.group(1) ?? '').trim();
      final attrs = m.group(2) ?? '';
      final inner = m.group(3) ?? '';
      final parsed = _parseBody(inner);
      if (parsed.items.isEmpty) return m.group(0) ?? '';
      var title = '';
      final attrMatch = _titleAttrRe.firstMatch(attrs);
      if (attrMatch != null) {
        title = _cleanTitle(attrMatch.group(1) ?? '');
      }
      if (title.isEmpty) title = parsed.title;
      if (title.isEmpty &&
          RegExp(r'[\u4e00-\u9fff]').hasMatch(tagName) &&
          tagName != '选项') {
        title = tagName;
      }
      blocks.add(
        PresetChoiceBlock(
          title: title.isNotEmpty ? title : '剧情行动选项',
          items: parsed.items,
        ),
      );
      return '';
    });

    // 3. 兜底识别 ```options / ```choices / ```选项 代码块
    work = work.replaceAllMapped(_rawChoiceFenceRe, (m) {
      final parsed = _parseBody(m.group(1) ?? '');
      if (parsed.items.length < 2) return m.group(0) ?? '';
      blocks.add(
        PresetChoiceBlock(
          title: parsed.title.isNotEmpty ? parsed.title : '剧情行动选项',
          items: parsed.items,
        ),
      );
      return '';
    });

    // 4. 兜底识别连续 <option> / <choice> 标签组
    work = work.replaceAllMapped(_rawConsecutiveOptionTagsRe, (m) {
      final parsed = _parseBody(m.group(0) ?? '');
      if (parsed.items.length < 2) return m.group(0) ?? '';
      blocks.add(
        PresetChoiceBlock(
          title: parsed.title.isNotEmpty ? parsed.title : '剧情行动选项',
          items: parsed.items,
        ),
      );
      return '';
    });

    // 5. 兜底识别历史消息里被旧正则包成 <details><summary>小此为你准备了几个选项哦~</summary>...</details> 的选项卡
    work = work.replaceAllMapped(_detailsBlockRe, (m) {
      final inner = m.group(1) ?? '';
      final sumMatch = _summaryTagRe.firstMatch(inner);
      if (sumMatch == null) return m.group(0) ?? '';
      final title = _cleanTitle(sumMatch.group(1) ?? '');
      if (title.isEmpty ||
          !_choiceSummaryHintRe.hasMatch(title) ||
          _foldSummaryExcludeRe.hasMatch(title)) {
        return m.group(0) ?? '';
      }
      final bodyOnly = inner.replaceFirst(_summaryTagRe, '');
      final parsed = _parseBody(bodyOnly);
      if (parsed.items.length < 2) return m.group(0) ?? '';
      blocks.add(PresetChoiceBlock(title: title, items: parsed.items));
      return '';
    });

    // 6. 流式阶段剥离尾部尚未闭合的选项标签，避免原标签闪现
    var hasPending = false;
    if (isStreaming) {
      final unclosed = _unclosedChoiceTailRe.firstMatch(work);
      if (unclosed != null) {
        hasPending = true;
        work = work.substring(0, unclosed.start);
      }
    }

    work = work.replaceAll(_multiBlankRe, '\n\n').trim();
    return PresetChoiceParseResult(
      cleanText: work,
      blocks: blocks,
      hasPendingChoiceBlock: hasPending,
    );
  }

  /// 仅剥离所有选项卡标签块，返回适合复制 / 导出 / 朗读的纯净剧情文本。
  static String stripChoiceBlocks(String rawText) {
    return extract(rawText, isStreaming: false).cleanText;
  }
}

/// 墨屿原生预设互动选项卡组件（还原 SillyTavern「小此选项 / 剧情选项」卡片体验）
/// - 最新回复默认展开，历史楼层自动收起为单行胶囊，避免刷屏；
/// - 轻点选项即可直接发送推进剧情，点右侧编辑图标可先填入输入框微调；
/// - 自适应深浅色主题、手机窄屏（360px）与桌面宽屏零溢出。
class PresetChoiceCard extends StatefulWidget {
  const PresetChoiceCard({
    super.key,
    required this.block,
    required this.accentColor,
    required this.initiallyExpanded,
    this.isInteractive = true,
    this.isGenerating = false,
    this.onSendChoice,
    this.onFillChoice,
  });

  final PresetChoiceBlock block;
  final Color accentColor;
  final bool initiallyExpanded;
  final bool isInteractive;
  final bool isGenerating;
  final ValueChanged<String>? onSendChoice;
  final ValueChanged<String>? onFillChoice;

  @override
  State<PresetChoiceCard> createState() => _PresetChoiceCardState();
}

class _PresetChoiceCardState extends State<PresetChoiceCard> {
  static const List<String> _fallbackEmojis = <String>[
    '✨',
    '🚀',
    '💬',
    '😈',
    '🔮',
    '🌙',
  ];

  late bool _expanded = widget.initiallyExpanded;
  int? _selectedIndex;

  @override
  void didUpdateWidget(covariant PresetChoiceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initiallyExpanded != widget.initiallyExpanded &&
        !widget.initiallyExpanded &&
        _selectedIndex != null) {
      _expanded = false;
    }
  }

  void _handleSend(int index, PresetChoiceItem item) {
    if (!widget.isInteractive || widget.isGenerating) return;
    final cb = widget.onSendChoice;
    if (cb == null) return;
    HapticFeedback.selectionClick();
    setState(() => _selectedIndex = index);
    cb(item.text);
  }

  void _handleFill(PresetChoiceItem item) {
    final cb = widget.onFillChoice;
    if (cb == null) return;
    HapticFeedback.selectionClick();
    cb(item.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.accentColor;
    final isDesktop = isDesktopTavernLayout(context);
    final isDark = tokens.isDark;

    final cardBgTop = isDark
        ? Color.alphaBlend(
            accent.withOpacityCompat(0.10),
            const Color(0xFF141320),
          ).withOpacityCompat(0.92)
        : Color.alphaBlend(
            accent.withOpacityCompat(0.06),
            tokens.surfaceElevated,
          ).withOpacityCompat(0.96);
    final cardBgBottom = isDark
        ? const Color(0xFF10101B).withOpacityCompat(0.95)
        : tokens.surfaceElevated.withOpacityCompat(0.98);

    return Container(
      key: const Key('preset_choice_card'),
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [cardBgTop, cardBgBottom],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: accent.withOpacityCompat(isDark ? 0.36 : 0.28),
          width: 1.05,
        ),
        boxShadow: [
          BoxShadow(
            color: (isDark ? Colors.black : accent)
                .withOpacityCompat(isDark ? 0.28 : 0.08),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 标题栏（带星光图标 + 渐变装饰条 + 折叠切换）
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(18),
                bottom: Radius.circular(_expanded ? 0 : 18),
              ),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  isDesktop ? 16 : 13,
                  isDesktop ? 12 : 10,
                  isDesktop ? 12 : 10,
                  isDesktop ? 11 : 9,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF59E0B)
                                .withOpacityCompat(isDark ? 0.16 : 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: const Icon(
                            Icons.auto_awesome_rounded,
                            size: 14.5,
                            color: Color(0xFFF59E0B),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            widget.block.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isDesktop ? 14.4 : 13.4,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withOpacityCompat(
                              isDark ? 0.16 : 0.11,
                            ),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${widget.block.items.length} 项',
                            style: TextStyle(
                              fontSize: 11.0,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: tokens.secondaryText,
                        ),
                      ],
                    ),
                    if (_expanded) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.center,
                        child: Container(
                          width: 56,
                          height: 2.5,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            gradient: LinearGradient(
                              colors: [
                                accent.withOpacityCompat(0.85),
                                tokens.secondaryAccent.withOpacityCompat(0.85),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),

          if (_expanded) ...[
            Divider(
              height: 1,
              color: tokens.glassBorder.withOpacityCompat(isDark ? 0.55 : 0.7),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                isDesktop ? 13 : 10,
                10,
                isDesktop ? 13 : 10,
                10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < widget.block.items.length; i++) ...[
                    _PresetChoiceOptionTile(
                      key: Key('preset_choice_item_$i'),
                      item: widget.block.items[i],
                      fallbackEmoji: _fallbackEmojis[i % _fallbackEmojis.length],
                      accentColor: accent,
                      isSelected: _selectedIndex == i,
                      enabled: widget.isInteractive &&
                          !widget.isGenerating &&
                          widget.onSendChoice != null,
                      canFill: widget.onFillChoice != null,
                      onTapSend: () => _handleSend(i, widget.block.items[i]),
                      onTapFill: () => _handleFill(widget.block.items[i]),
                    ),
                    if (i != widget.block.items.length - 1)
                      const SizedBox(height: 8),
                  ],
                  if (widget.isInteractive &&
                      (widget.onSendChoice != null ||
                          widget.onFillChoice != null)) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(
                          Icons.touch_app_rounded,
                          size: 12.5,
                          color: tokens.secondaryText.withOpacityCompat(0.72),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            widget.isGenerating
                                ? '正在演绎剧情，稍候即可点击新选项'
                                : '轻点选项立即发送，点右侧图标可填入输入框微调',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.2,
                              color: tokens.secondaryText.withOpacityCompat(0.76),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PresetChoiceOptionTile extends StatefulWidget {
  const _PresetChoiceOptionTile({
    super.key,
    required this.item,
    required this.fallbackEmoji,
    required this.accentColor,
    required this.isSelected,
    required this.enabled,
    required this.canFill,
    required this.onTapSend,
    required this.onTapFill,
  });

  final PresetChoiceItem item;
  final String fallbackEmoji;
  final Color accentColor;
  final bool isSelected;
  final bool enabled;
  final bool canFill;
  final VoidCallback onTapSend;
  final VoidCallback onTapFill;

  @override
  State<_PresetChoiceOptionTile> createState() =>
      _PresetChoiceOptionTileState();
}

class _PresetChoiceOptionTileState extends State<_PresetChoiceOptionTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDark = tokens.isDark;
    final isDesktop = isDesktopTavernLayout(context);
    final highlight = widget.isSelected || (_hovered && widget.enabled);
    final activeBorder = widget.isSelected
        ? const Color(0xFF34D399)
        : widget.accentColor;

    final tileBg = highlight
        ? Color.alphaBlend(
            activeBorder.withOpacityCompat(isDark ? 0.14 : 0.09),
            isDark ? const Color(0xFF1B1C2B) : tokens.surfaceElevated,
          )
        : (isDark
            ? Colors.white.withOpacityCompat(0.045)
            : tokens.scaffoldBg.withOpacityCompat(0.78));

    final displayEmoji = widget.item.emoji.isNotEmpty
        ? widget.item.emoji
        : widget.fallbackEmoji;

    return MouseRegion(
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: tileBg,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: highlight
                ? activeBorder.withOpacityCompat(isDark ? 0.85 : 0.72)
                : tokens.glassBorder.withOpacityCompat(isDark ? 0.72 : 0.85),
            width: highlight ? 1.35 : 0.95,
          ),
          boxShadow: highlight
              ? [
                  BoxShadow(
                    color: activeBorder.withOpacityCompat(isDark ? 0.22 : 0.12),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                ]
              : const [],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: widget.enabled ? widget.onTapSend : null,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isDesktop ? 13 : 11,
                isDesktop ? 11 : 9.5,
                8,
                isDesktop ? 11 : 9.5,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    margin: const EdgeInsets.only(top: 1),
                    decoration: BoxDecoration(
                      color: (highlight ? activeBorder : tokens.primaryText)
                          .withOpacityCompat(isDark ? 0.14 : 0.08),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      displayEmoji,
                      style: const TextStyle(fontSize: 15, height: 1.0),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.item.label.isNotEmpty) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 4),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6.5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: widget.accentColor.withOpacityCompat(
                                isDark ? 0.18 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              widget.item.label,
                              style: TextStyle(
                                fontSize: 10.8,
                                fontWeight: FontWeight.w700,
                                color: widget.accentColor,
                              ),
                            ),
                          ),
                        ],
                        Text(
                          widget.item.text,
                          locale: const Locale('zh', 'CN'),
                          style: TextStyle(
                            fontSize: isDesktop ? 13.8 : 13.1,
                            height: 1.52,
                            fontWeight: FontWeight.w500,
                            color: widget.enabled || widget.canFill
                                ? tokens.primaryText
                                : tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (widget.canFill) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: '填入输入框微调',
                      child: InkWell(
                        key: Key('preset_choice_fill_${widget.item.text.hashCode}'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: widget.onTapFill,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.edit_note_rounded,
                            size: 18,
                            color: tokens.secondaryText.withOpacityCompat(0.82),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
