import 'dart:collection';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import 'preset_choice_card.dart';

/// 状态栏或正文中的内嵌图片节点
@immutable
class RpInlineImage {
  const RpInlineImage({
    required this.url,
    this.alt = '',
  });

  final String url;
  final String alt;
}

/// 剧情正文分词类型：
/// - `prose`：普通正文/叙述描写（含 AI 以单星号 `*...*` 包裹的动作/环境叙述，自动剥离外层星号并保留内部对话与重点高亮）
/// - `thought`：括号内心旁白（`(角色：*内心*)`、`（角色：内心）`、独立成行括号内心、`(*内心*)`）
/// - `dialogue`：人物对话（`「…」` / `『…』` / `“…”`）
/// - `emphasis`：`**重点强调**`（归属正文族内等粗加粗）
enum RpProseTokenKind {
  prose,
  thought,
  dialogue,
  emphasis,
}

/// 分词后的单段正文节点
class RpProseToken {
  const RpProseToken(this.text, this.kind);

  final String text;
  final RpProseTokenKind kind;
}

/// 酒馆专属 RP 富文本排版渲染器（三元独立样式版）：
/// - 正文文本 / 人物对话 / 内心旁白 彻底拆分，各自支持独立自定义字体、颜色、粗细、字号与正斜体风格；
/// - 全部采用 `Text.rich(..., locale: Locale('zh', 'CN'))` 并显式锁定单族中文主字体与回退链，
///   彻底根治 Windows DirectWrite 裸 `RichText` + `w500` 触发中日字体分裂导致的「同色对话有的粗有的细」问题；
/// - 原生修复 `(角色：*内心独白*)`、`（角色：内心独白）` 等括号内心旁白头尾括号割裂与斜体锯齿问题；
/// - 原生支持外部预设 / 角色卡常见的折叠块（`<details>` / `<think>` / `<状态栏>` 等）。
class RichRpText extends StatelessWidget {
  const RichRpText({
    super.key,
    required this.text,
    required this.fontSize,
    required this.lineHeight,
    required this.isStreaming,
    this.isUserMessage = false,
    this.globalFontPreset,
    this.proseStyle,
    this.dialogueStyle,
    this.thoughtStyle,
    this.bubbleTextColorOverride,
    this.bubbleTextShadows,
  });

  final String text;
  final double fontSize;
  final double lineHeight;
  final bool isStreaming;
  final bool isUserMessage;
  final TavernFontPreset? globalFontPreset;
  final RpTextStyleConfig? proseStyle;
  final RpTextStyleConfig? dialogueStyle;
  final RpTextStyleConfig? thoughtStyle;
  final Color? bubbleTextColorOverride;
  final List<Shadow>? bubbleTextShadows;

  /// 按优先级严格匹配：
  /// 1. 人物对话引号：`「...」` / `『...』` / `“...”`
  /// 2. 括号内含星号内心：`(角色：*内心*)` / `（角色：*内心*）` / `(*内心*)`（整句归为内心旁白并剥离内部 `*`）
  /// 3. 含冒号标识的括号内心独白：`(白露·绯羽：反正刚才……)` / `（内心：……）`（排除 `((OOC))` / `(OOC: ...)`）
  /// 4. 独立成行的心理独白括号（>=4 字符，排除 `((OOC))` / `(OOC: ...)`）
  /// 5. 双星号强调：`**重点**`
  /// 6. 单星号叙述/动作段落：`*环境或动作叙述*`（剥离外层星号并按正文递归分词，绝不误判为斜体内心旁白）
  static final RegExp _tokenPattern = RegExp(
    r'(「[^」]+」|『[^』]+』|“[^”]+”)|'
    r'((?<![\(（])[\(（](?![\(（])[^\n\)）*]{0,28}\*[^*\n]+\*[^\n\)）]*[\)）](?![\)）]))|'
    r'((?<![\(（])[\(（](?![\(（])[^\n\)）]{1,24}[：:][^\n\)）]{2,}[\)）](?![\)）]))|'
    r'((?:^|(?<=\n))[ \t]*[\(（](?![\(（])[^\n\)）]{4,}[\)）](?![\)）])(?=[ \t]*(?:\n|$)))|'
    r'(\*\*[^*\n]+\*\*)|'
    r'((?<!\*)\*(?!\*)(?!\s)(?:[^*\n]|\*\*[^*\n]+\*\*)+?(?<!\s)(?<!\*)\*(?!\*))',
  );

  static final RegExp _oocParentheticalRe = RegExp(
    r'^[ \t]*[\(（][ \t]*ooc(?:\b|[\s：:，,.\)）])',
    caseSensitive: false,
  );
  static final RegExp _pairedAsteriskRe = RegExp(r'\*([^*\n]+)\*');

  static final RegExp _htmlCommentRe = RegExp(r'<!--[\s\S]*?-->');

  /// 清理 ST 美化正则生成的已闭合 `<style>`/`<script>`/`<svg>` 网页代码块
  static final RegExp _htmlNoiseBlockRe = RegExp(
    r'<(style|script|svg)\b[^>]*>[\s\S]*?</\1\s*>',
    caseSensitive: false,
  );

  /// 仅清理被旧版截断的未闭合样式头到下一个结构标签为止，绝不一路吞到文末正文
  static final RegExp _unclosedStyleBlockRe = RegExp(
    r'<(?:style|script)(?=[\s/>])[^>]*>[\s\S]*?(?=<(?:details|summary|now_plot|content|story|text|正文)(?=[\s/>]))',
    caseSensitive: false,
  );
  static final RegExp _htmlWrapperTagRe = RegExp(
    r'</?(?:div|span|section|article|header|footer|main|aside|nav|figure|figcaption|table|thead|tbody|tfoot|tr|td|th|colgroup|col|caption|button|center|font|picture|source|marquee|small|label|hr|now_plot|plot|content|story|body_text|main_text|正文)(?=[\s/>])[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _htmlImgTagRe = RegExp(
    r'<img(?=\s|/|>)[\s\S]*?>',
    caseSensitive: false,
  );
  static final RegExp _htmlImgAttrRe = RegExp(
    r'''\b(src|data-src|data-original|data-lazy-src|srcset|alt)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
    caseSensitive: false,
  );
  static final RegExp _htmlBgImgTagRe = RegExp(
    r'''<(?:div|span|td|section|figure)\b[^>]*\bstyle\s*=\s*(["'])([^"']*background(?:-image)?\s*:[^"']*url\([^)]+\)[^"']*)\1[^>]*>''',
    caseSensitive: false,
  );
  static final RegExp _cssUrlRe = RegExp(
    r'''url\(\s*["']?([^"')\s]+)["']?\s*\)''',
    caseSensitive: false,
  );
  static final RegExp _safeDataImageRe = RegExp(
    r'^data:image/(?:png|jpeg|jpg|webp|gif|avif|bmp);base64,[A-Za-z0-9+/=\s]+$',
    caseSensitive: false,
  );
  static final RegExp _markdownImageRe = RegExp(
    r'!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*"|\s+' "'" r"[^']*'" r')?\s*\)',
  );
  static final RegExp _statusBlockContainerRe = RegExp(
    r'<(statusblock|status_block)(?:\s[^>]*)?>([\s\S]*?)</\1\s*>',
    caseSensitive: false,
  );
  static final RegExp _statusBlockTagOnlyRe = RegExp(
    r'</?(?:statusblock|status_block)(?:\s[^>]*)?>',
    caseSensitive: false,
  );

  static String _unescapeHtmlAttr(String raw) {
    return raw
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }

  static String _sanitizeInlineImageUrl(String raw) {
    var u = _unescapeHtmlAttr(raw).trim();
    if (u.isEmpty) return '';
    if (u.startsWith('//')) {
      u = 'https:$u';
    }
    final low = u.toLowerCase();
    if (low.startsWith('https://') || low.startsWith('http://')) {
      return u
          .replaceAll(' ', '%20')
          .replaceAll('(', '%28')
          .replaceAll(')', '%29');
    }
    if (u.startsWith('/uploads/') || u.startsWith('/official-media/')) {
      return u.replaceAll(' ', '%20');
    }
    if (_safeDataImageRe.hasMatch(u) && u.length <= 4000000) {
      return u.replaceAll(RegExp(r'\s+'), '');
    }
    return '';
  }

  /// 将 HTML `<img ...>` 与内联背景图无损转换为标准 Markdown 图片语法 `![alt](url)`
  static String normalizeHtmlImagesToMarkdown(String raw) {
    if (raw.isEmpty || !raw.contains('<')) return raw;
    final seen = <String>{};
    var out = raw.replaceAllMapped(_htmlImgTagRe, (m) {
      final tag = m.group(0) ?? '';
      final attrs = <String, String>{};
      for (final am in _htmlImgAttrRe.allMatches(tag)) {
        final k = (am.group(1) ?? '').toLowerCase();
        final v = am.group(2) ?? am.group(3) ?? am.group(4) ?? '';
        if (!attrs.containsKey(k) || attrs[k]!.isEmpty) {
          attrs[k] = v;
        }
      }
      var rawSrc = attrs['src'] ??
          attrs['data-src'] ??
          attrs['data-original'] ??
          attrs['data-lazy-src'] ??
          '';
      if (rawSrc.isEmpty && (attrs['srcset'] ?? '').isNotEmpty) {
        final first = attrs['srcset']!.split(',').first.trim();
        rawSrc = first.split(RegExp(r'\s+')).first;
      }
      final safeUrl = _sanitizeInlineImageUrl(rawSrc);
      if (safeUrl.isEmpty) return '';
      seen.add(safeUrl);
      final alt = _unescapeHtmlAttr(attrs['alt'] ?? '')
          .replaceAll(RegExp(r'[\[\]\r\n]+'), ' ')
          .trim();
      final clippedAlt = alt.length > 60 ? alt.substring(0, 60) : alt;
      return '\n![$clippedAlt]($safeUrl)\n';
    });

    if (out.toLowerCase().contains('background') &&
        out.toLowerCase().contains('url(')) {
      out = out.replaceAllMapped(_htmlBgImgTagRe, (m) {
        final styleVal = m.group(2) ?? '';
        final um = _cssUrlRe.firstMatch(styleVal);
        if (um == null) return m.group(0) ?? '';
        final safeUrl = _sanitizeInlineImageUrl(um.group(1) ?? '');
        if (safeUrl.isEmpty || seen.contains(safeUrl)) {
          return m.group(0) ?? '';
        }
        seen.add(safeUrl);
        return '${m.group(0)}\n![]($safeUrl)\n';
      });
    }
    return out;
  }

  /// 提取文本中的全部合法图片与剩余纯正文（供折叠状态栏图文分栏渲染与单元测试使用）
  static ({List<RpInlineImage> images, String text}) extractInlineImages(
    String raw,
  ) {
    final normalized = normalizeHtmlImagesToMarkdown(raw);
    if (!normalized.contains('![')) {
      return (images: const <RpInlineImage>[], text: normalized.trim());
    }
    final images = <RpInlineImage>[];
    final seenUrls = <String>{};
    final cleanedText = normalized.replaceAllMapped(_markdownImageRe, (m) {
      final alt = (m.group(1) ?? '').trim();
      final safeUrl = _sanitizeInlineImageUrl(m.group(2) ?? '');
      if (safeUrl.isEmpty) return m.group(0) ?? '';
      if (seenUrls.add(safeUrl)) {
        images.add(RpInlineImage(url: safeUrl, alt: alt));
      }
      return '';
    });
    final compactText =
        cleanedText.replaceAll(_multiBlankLineRe, '\n\n').trim();
    return (images: images, text: compactText);
  }

  static String _unwrapStatusBlockContainers(String text) {
    if (!text.toLowerCase().contains('status')) return text;
    var out = text.replaceAllMapped(_statusBlockContainerRe, (m) {
      final inner = m.group(2) ?? '';
      if (inner.toLowerCase().contains('<details')) {
        return '\n${inner.trim()}\n';
      }
      return m.group(0) ?? '';
    });
    final lower = out.toLowerCase();
    if ((lower.contains('<statusblock') || lower.contains('<status_block')) &&
        lower.contains('<details') &&
        !lower.contains('</statusblock') &&
        !lower.contains('</status_block')) {
      out = out.replaceAll(_statusBlockTagOnlyRe, '');
    }
    return out;
  }
  static final RegExp _emptyFenceRe = RegExp(
    r'(?:^|\n)[ \t]*```(?:html|css|js|javascript)?[ \t]*(?=\n|$)',
    caseSensitive: false,
  );
  static final RegExp _multiBlankLineRe = RegExp(r'\n{3,}');

  /// 严禁折叠的正文包裹标签与标准排版 HTML 标签（确保绝不误折正文）
  static const Set<String> _nonCollapsibleTags = {
    'details',
    'summary',
    'now_plot',
    'plot',
    'content',
    'story',
    'story_text',
    'body_text',
    'main_text',
    'text',
    'response',
    'reply',
    'output',
    'narrative',
    'scene',
    'chapter',
    'prose',
    '正文',
    '正文内容',
    '剧情',
    '小说',
    'moyu_choices',
    'div',
    'span',
    'p',
    'a',
    'b',
    'i',
    'u',
    's',
    'em',
    'strong',
    'small',
    'big',
    'sub',
    'sup',
    'mark',
    'del',
    'ins',
    'br',
    'hr',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'ul',
    'ol',
    'li',
    'dl',
    'dt',
    'dd',
    'table',
    'thead',
    'tbody',
    'tfoot',
    'tr',
    'td',
    'th',
    'pre',
    'code',
    'blockquote',
    'q',
    'cite',
    'abbr',
    'time',
    'img',
    'figure',
    'figcaption',
    'section',
    'article',
    'header',
    'footer',
    'main',
    'aside',
    'nav',
    'button',
    'input',
    'select',
    'option',
    'textarea',
    'label',
    'form',
    'style',
    'script',
    'svg',
    'iframe',
    'canvas',
    'video',
    'audio',
    'source',
    'dialog',
  };

  /// 常见预设/世界书/角色卡辅助推理、检定计算、变量与日志标签白名单
  static const Set<String> _exactCollapsibleTags = {
    'think',
    'thinking',
    'thought',
    'thoughts',
    'thinking_process',
    'thought_process',
    'chain_of_thought',
    'draft',
    'cot',
    'analysis',
    'reasoning',
    'plan',
    'planning',
    'review',
    'check',
    'checklist',
    'scratchpad',
    'reflection',
    'self_check',
    'audit',
    'verification',
    'tucao',
    'advice',
    'plot_guidance',
    'inner_monologue',
    'dice',
    'dice_calculation',
    'dice_roll',
    'roll',
    'roll_result',
    'calculation',
    'calc',
    'rng',
    'random',
    'seed',
    'judge',
    'judgment',
    'judgement',
    'verdict',
    'probability',
    'skill_check',
    'check_result',
    'combat_calc',
    'memory',
    'summary',
    'summary_format',
    'update',
    'table_update',
    'stat',
    'stats',
    'statusblock',
    'status_block',
    'status_bar',
    'variable',
    'variables',
    'update_variable',
    'update_variables',
    'variable_update',
    'state_update',
    'world_state',
    'character_state',
    'story_state',
    'ooc',
    'note',
    'notes',
    'archive',
    'archive_log',
    'log',
    'logs',
    'record',
    'records',
    'system',
    'system_info',
    'system_log',
    'system_check',
    'debug',
    'meta',
    '小剧场',
    '状态栏',
    '思考',
    '思考过程',
    '思维链',
    '草稿',
    '审查',
    '规划',
    '吐槽',
    '反思',
    '自检',
    '建议',
    '记忆',
    '摘要',
    '总结',
    '内心',
    '剧场',
    '记录',
    '档案',
    '日志',
    '系统',
    '备注',
    '检定',
    '判定',
    '骰子',
    '骰子检定',
    '骰子计算',
    '计算',
    '推演',
    '随机',
    '数值计算',
    '变量',
    '变量更新',
    '数值',
    '属性',
  };

  /// 泛化识别第三方预设/世界书自定义复合 XML 标签（如 `<dice_calculation>`、`<konatan_planning~>`、`<UpdateVariable>`、`<combat_roll>`、`<剧情推演>`）
  static final RegExp _compoundCollapsibleStemRe = RegExp(
    r'(?:^|[_\-~])(?:think|thinking|thought|cot|reason|reasoning|plan|planning|draft|calc|calculation|dice|roll|rng|seed|judge|judgment|judgement|verdict|check|review|audit|var|variable|variables|stat|stats|status|state|update|log|logs|record|archive|memory|summary|meta|debug|system|tucao|advice|guidance|scratchpad|reflection|analysis|ooc|note|notes)(?:$|[_\-~])',
    caseSensitive: false,
  );
  static final RegExp _camelOrZhCollapsibleRe = RegExp(
    r'think|thought|reasoning|planning|calculation|dice|variable|scratchpad|tucao|检定|判定|骰子|计算|推演|思考|思维|变量|状态|记录|日志|档案|摘要|总结|草稿|规划|审查|吐槽|系统',
    caseSensitive: false,
  );

  static bool isCollapsibleTagName(String rawTag) {
    final low = rawTag.trim().toLowerCase();
    if (low.isEmpty || _nonCollapsibleTags.contains(low)) return false;
    if (_exactCollapsibleTags.contains(low)) return true;
    if (_compoundCollapsibleStemRe.hasMatch(low)) return true;
    return _camelOrZhCollapsibleRe.hasMatch(low);
  }

  /// 匹配 `<details>...</details>` 或外部预设/世界书/角色卡的成对自定义 XML 标签候选块
  static final RegExp _xmlBlockCandidateRe = RegExp(
    r'<details(?=\s|>)[^>]*>([\s\S]*?)</details\s*>|'
    r'<([A-Za-z_\u4e00-\u9fff][A-Za-z0-9_\u4e00-\u9fff~-]{0,47})(?=\s|>)[^>]*>([\s\S]*?)</\2\s*>',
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
  static final RegExp _openXmlTagRe = RegExp(
    r'<([A-Za-z_\u4e00-\u9fff][A-Za-z0-9_\u4e00-\u9fff~-]{0,47})(?=[\s>]|$)',
    caseSensitive: false,
  );

  // 非流式历史消息结构与正文分词 LRU 缓存：防止列表滚动或新消息流式刷屏时反复重跑大型正则
  static final LinkedHashMap<String, List<_RpSegment>> _segmentCache =
      LinkedHashMap<String, List<_RpSegment>>();
  static final LinkedHashMap<String, List<RpProseToken>> _proseTokenCache =
      LinkedHashMap<String, List<RpProseToken>>();
  static const int _maxSegmentCacheSize = 160;
  static const int _maxProseTokenCacheSize = 240;
  static const int _maxSegmentCacheChars = 240000;
  static const int _maxProseTokenCacheChars = 240000;
  static int _segmentCacheChars = 0;
  static int _proseTokenCacheChars = 0;

  static final RegExp _streamingTagScanRe = RegExp(
    r'<(/?)([A-Za-z_\u4e00-\u9fff][A-Za-z0-9_\u4e00-\u9fff~-]{0,47})(?=\s|>)[^>]*>',
    caseSensitive: false,
  );

  @visibleForTesting
  static ({String stablePrefix, String activeTail}) splitStreamingPrefixForTest(
    String rawInput,
  ) {
    var boundary = rawInput.lastIndexOf('\n\n');
    if (boundary <= 0) {
      return (stablePrefix: '', activeTail: rawInput);
    }
    final openStack = <({String tag, int start})>[];
    final prefixSlice = rawInput.substring(0, boundary);
    for (final m in _streamingTagScanRe.allMatches(prefixSlice)) {
      final isClosing = m.group(1) == '/';
      final tag = m.group(2)!.toLowerCase();
      if (tag != 'details' &&
          tag != 'style' &&
          tag != 'script' &&
          !isCollapsibleTagName(tag)) {
        continue;
      }
      if (isClosing) {
        for (var i = openStack.length - 1; i >= 0; i--) {
          if (openStack[i].tag == tag) {
            openStack.removeRange(i, openStack.length);
            break;
          }
        }
      } else {
        openStack.add((tag: tag, start: m.start));
      }
    }
    if (openStack.isNotEmpty) {
      final outermostStart = openStack.first.start;
      if (outermostStart <= 0) {
        return (stablePrefix: '', activeTail: rawInput);
      }
      boundary = rawInput.substring(0, outermostStart).lastIndexOf('\n\n');
      if (boundary <= 0) {
        return (stablePrefix: '', activeTail: rawInput);
      }
    }
    return (
      stablePrefix: rawInput.substring(0, boundary),
      activeTail: rawInput.substring(boundary + 2),
    );
  }

  /// 纯函数分词入口（便于单测直接校验对话/内心旁白/正文三元切分）
  static List<RpProseToken> tokenizeProse(String prose) {
    final rawTokens = _tokenizeProseInternal(prose, depth: 0);
    if (rawTokens.length <= 1) return rawTokens;

    // 合并相邻普通正文片段，避免剥离外层单星号后产生冗余 TextSpan
    final merged = <RpProseToken>[rawTokens.first];
    for (var i = 1; i < rawTokens.length; i++) {
      final curr = rawTokens[i];
      final prev = merged.last;
      if (prev.kind == RpProseTokenKind.prose &&
          curr.kind == RpProseTokenKind.prose) {
        merged[merged.length - 1] = RpProseToken(
          '${prev.text}${curr.text}',
          RpProseTokenKind.prose,
        );
      } else {
        merged.add(curr);
      }
    }
    return merged;
  }

  static List<RpProseToken> _tokenizeProseInternal(
    String prose, {
    required int depth,
  }) {
    final tokens = <RpProseToken>[];
    var cursor = 0;
    for (final match in _tokenPattern.allMatches(prose)) {
      if (match.start > cursor) {
        tokens.add(
          RpProseToken(
            prose.substring(cursor, match.start),
            RpProseTokenKind.prose,
          ),
        );
      }
      if (match.group(1) != null) {
        // 人物对话引号
        tokens.add(RpProseToken(match.group(1)!, RpProseTokenKind.dialogue));
      } else if (match.group(2) != null) {
        // 括号内含星号内心：如 (白露·绯羽：*反正刚才……*) -> 仅剥离成对格式星号，保留算式乘号
        final seg = match.group(2)!;
        if (_oocParentheticalRe.hasMatch(seg)) {
          tokens.add(RpProseToken(seg, RpProseTokenKind.prose));
        } else {
          final raw = seg.replaceAllMapped(_pairedAsteriskRe, (m) => m.group(1)!);
          tokens.add(RpProseToken(raw, RpProseTokenKind.thought));
        }
      } else if (match.group(3) != null) {
        // 含角色名/冒号的括号内心独白：如 (白露·绯羽：反正刚才……)
        final seg = match.group(3)!;
        if (_oocParentheticalRe.hasMatch(seg)) {
          tokens.add(RpProseToken(seg, RpProseTokenKind.prose));
        } else {
          final cleaned = seg.contains('*')
              ? seg.replaceAllMapped(_pairedAsteriskRe, (m) => m.group(1)!)
              : seg;
          tokens.add(RpProseToken(cleaned, RpProseTokenKind.thought));
        }
      } else if (match.group(4) != null) {
        // 独立成行的括号内心独白
        final seg = match.group(4)!;
        if (_oocParentheticalRe.hasMatch(seg)) {
          tokens.add(RpProseToken(seg, RpProseTokenKind.prose));
        } else {
          final cleaned = seg.contains('*')
              ? seg.replaceAllMapped(_pairedAsteriskRe, (m) => m.group(1)!)
              : seg;
          tokens.add(RpProseToken(cleaned, RpProseTokenKind.thought));
        }
      } else if (match.group(5) != null) {
        // **重点强调**
        final seg = match.group(5)!;
        final inner = seg.length > 4 ? seg.substring(2, seg.length - 2) : seg;
        tokens.add(RpProseToken(inner, RpProseTokenKind.emphasis));
      } else if (match.group(6) != null) {
        // *叙述/动作段落*：剥离外层单星号并按正文递归分词，保留内部「对话」、**重点**与(括号内心)
        final seg = match.group(6)!;
        final inner = seg.length > 2 ? seg.substring(1, seg.length - 1) : seg;
        if (depth < 2 && inner.isNotEmpty) {
          tokens.addAll(_tokenizeProseInternal(inner, depth: depth + 1));
        } else {
          tokens.add(RpProseToken(inner, RpProseTokenKind.prose));
        }
      }
      cursor = match.end;
    }
    if (cursor < prose.length) {
      tokens.add(
        RpProseToken(prose.substring(cursor), RpProseTokenKind.prose),
      );
    }
    return tokens;
  }

  static final RegExp _diceCalcTitleRe = RegExp(
    r'dice|roll|calc|rng|seed|judge|verdict|probability|检定|判定|骰子|计算|推演|随机|数值计算',
    caseSensitive: false,
  );
  static final RegExp _thinkTitleRe = RegExp(
    r'think|thought|cot|reason|plan|draft|analysis|review|check|audit|verif|scratchpad|reflect|tucao|advice|guidance|monologue|思考|思维|草稿|审查|规划|吐槽|反思|自检|建议',
    caseSensitive: false,
  );
  static final RegExp _varStatTitleRe = RegExp(
    r'update|var|stat|state|status|变量|状态|数值|属性',
    caseSensitive: false,
  );
  static final RegExp _archiveTitleRe = RegExp(
    r'archive|log|record|system|debug|meta|记录|档案|日志|系统',
    caseSensitive: false,
  );

  static String _friendlyTitleForTag(String tag) {
    final low = tag.toLowerCase();
    switch (low) {
      case 'memory':
      case '记忆':
        return '记忆摘要';
      case 'summary':
      case 'summary_format':
      case '摘要':
      case '总结':
        return '剧情总结';
      case 'ooc':
      case 'note':
      case 'notes':
      case '备注':
        return '作者 / OOC 备注';
      case '小剧场':
      case '剧场':
        return '附加小剧场';
      case '内心':
        return '角色内心独白';
    }
    if (_diceCalcTitleRe.hasMatch(low)) return '检定 / 推演计算';
    if (_thinkTitleRe.hasMatch(low)) return '思维链 · 推理过程';
    if (_varStatTitleRe.hasMatch(low)) return '状态 / 变量记录';
    if (_archiveTitleRe.hasMatch(low)) return 'ARCHIVE LOG / 记录';
    if (low.contains('memory') || low.contains('记忆')) return '记忆摘要';
    if (low.contains('summary') || low.contains('摘要') || low.contains('总结')) {
      return '剧情总结';
    }
    if (low.contains('ooc') || low.contains('note')) return '作者 / OOC 备注';
    return tag;
  }

  static String _cleanInnerBlockText(String raw) {
    return normalizeHtmlImagesToMarkdown(raw)
        .replaceAll(_brTagRe, '\n')
        .replaceAll(_stripSimpleHtmlRe, '')
        .replaceAll(_htmlWrapperTagRe, '')
        .replaceAll(_multiBlankLineRe, '\n\n')
        .trim();
  }

  List<_RpSegment> _parseSegmentsCached(
    String rawInput, {
    bool allowCache = true,
    bool trimUnclosedTail = false,
  }) {
    if (allowCache) {
      final cached = _segmentCache.remove(rawInput);
      if (cached != null) {
        _segmentCache[rawInput] = cached;
        return cached;
      }
    }
    final parsed = _parseSegments(rawInput, trimUnclosedTail: trimUnclosedTail);
    if (allowCache && rawInput.length <= 40000) {
      _segmentCache[rawInput] = parsed;
      _segmentCacheChars += rawInput.length;
      while (_segmentCache.length > _maxSegmentCacheSize ||
          _segmentCacheChars > _maxSegmentCacheChars) {
        final key = _segmentCache.keys.first;
        _segmentCacheChars -= key.length;
        _segmentCache.remove(key);
      }
    }
    return parsed;
  }

  List<_RpSegment> _parseSegments(
    String rawInput, {
    bool trimUnclosedTail = false,
  }) {
    var cleaned = rawInput
        .replaceAll(_htmlCommentRe, '')
        .replaceAll(_htmlNoiseBlockRe, '');
    if (_styleScriptOpenRe.hasMatch(cleaned)) {
      cleaned = cleaned.replaceAll(_unclosedStyleBlockRe, '');
    }
    cleaned = normalizeHtmlImagesToMarkdown(cleaned);
    cleaned = cleaned
        .replaceAll(_brTagRe, '\n')
        .replaceAll(_htmlWrapperTagRe, '')
        .replaceAll(_emptyFenceRe, '\n');
    cleaned = _unwrapStatusBlockContainers(cleaned);
    cleaned = cleaned.replaceAll(_multiBlankLineRe, '\n\n');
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
    var searchStart = 0;

    while (searchStart < cleaned.length) {
      final m = _xmlBlockCandidateRe.firstMatch(cleaned.substring(searchStart));
      if (m == null) break;
      final matchStart = searchStart + m.start;
      final matchEnd = searchStart + m.end;

      final isDetails = m.group(1) != null;
      final tagName = m.group(2) ?? '';
      if (!isDetails && !isCollapsibleTagName(tagName)) {
        // 非折叠标签：不吞正文，跳过当前 `<` 继续向内查找可能嵌套的折叠块
        searchStart = matchStart + 1;
        continue;
      }

      if (matchStart > cursor) {
        final prose = cleaned.substring(cursor, matchStart).trim();
        if (prose.isNotEmpty) {
          segments.add(_RpSegment.prose(prose));
        }
      }

      if (isDetails) {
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
      } else if (m.group(3) != null) {
        final body = _cleanInnerBlockText(m.group(3)!);
        if (body.isNotEmpty) {
          segments.add(
            _RpSegment.collapsible(
              title: _friendlyTitleForTag(tagName),
              body: body,
            ),
          );
        }
      }
      cursor = matchEnd;
      searchStart = matchEnd;
    }

    if (cursor < cleaned.length) {
      var tail = cleaned.substring(cursor);
      _RpSegment? pendingCollapsible;
      // 无论流式输出中还是因长度截断导致末尾出现未闭合的 <details / <think / <dice_calculation 等标签，
      // 均立即收进折叠卡，避免推理/检定过程撑高气泡或裸露在正文中
      for (final openMatch in _openXmlTagRe.allMatches(tail)) {
        final tag = (openMatch.group(1) ?? '').toLowerCase();
        final eligible = tag == 'details' ||
            isCollapsibleTagName(tag) ||
            (trimUnclosedTail && tag == 'status');
        if (!eligible) continue;
        final closeAngleIdx = tail.indexOf('>', openMatch.end);
        if (closeAngleIdx == -1) {
          if (trimUnclosedTail) {
            tail = tail.substring(0, openMatch.start);
          }
          break;
        }
        if (closeAngleIdx > openMatch.end && tail[closeAngleIdx - 1] == '/') {
          continue;
        }
        var bodyRaw = tail.substring(closeAngleIdx + 1);
        tail = tail.substring(0, openMatch.start);
        var title = tag == 'details' ? '折叠内容' : _friendlyTitleForTag(tag);
        if (tag == 'details') {
          final sumMatch = _summaryTagRe.firstMatch(bodyRaw);
          if (sumMatch != null) {
            final parsedTitle = _cleanInnerBlockText(sumMatch.group(1) ?? '');
            if (parsedTitle.isNotEmpty) {
              title = parsedTitle;
            }
            bodyRaw = bodyRaw.replaceFirst(_summaryTagRe, '');
          }
        }
        final body = _cleanInnerBlockText(bodyRaw);
        if (body.isNotEmpty || trimUnclosedTail) {
          pendingCollapsible = _RpSegment.collapsible(
            title: title,
            body: body.isNotEmpty ? body : '正在生成内容…',
            isStreamingPending: trimUnclosedTail,
          );
        }
        break;
      }
      final trimmedTail = tail.trim();
      if (trimmedTail.isNotEmpty) {
        segments.add(_RpSegment.prose(trimmedTail));
      }
      if (pendingCollapsible != null) {
        segments.add(pendingCollapsible);
      }
    }

    return segments;
  }

  List<RpProseToken> _tokenizeProseCached(String prose, {bool allowCache = true}) {
    if (allowCache) {
      final cached = _proseTokenCache.remove(prose);
      if (cached != null) {
        _proseTokenCache[prose] = cached;
        return cached;
      }
    }
    final tokens = tokenizeProse(prose);
    if (allowCache && prose.length <= 24000) {
      _proseTokenCache[prose] = tokens;
      _proseTokenCacheChars += prose.length;
      while (_proseTokenCache.length > _maxProseTokenCacheSize || _proseTokenCacheChars > _maxProseTokenCacheChars) {
        final key = _proseTokenCache.keys.first; _proseTokenCacheChars -= key.length;
        _proseTokenCache.remove(key);
      }
    }
    return tokens;
  }

  ({
    TavernFontPreset globalFont,
    RpTextStyleConfig prose,
    RpTextStyleConfig dialogue,
    RpTextStyleConfig thought,
  }) _resolveConfigs(BuildContext context) {
    UiPreferences? inheritedPrefs;
    if (globalFontPreset == null ||
        proseStyle == null ||
        dialogueStyle == null ||
        thoughtStyle == null) {
      try {
        inheritedPrefs = ProviderScope.containerOf(context, listen: false)
            .read(uiPreferencesProvider);
      } catch (_) {
        inheritedPrefs = null;
      }
    }
    final effectiveGlobalFont = globalFontPreset ??
        inheritedPrefs?.fontPreset ??
        TavernFontPreset.systemDefault;
    final effectiveProse = proseStyle ??
        inheritedPrefs?.proseStyle ??
        RpTextStyleConfig.defaultProse.copyWith(fontSize: fontSize);
    final effectiveDialogue = dialogueStyle ??
        inheritedPrefs?.dialogueStyle ??
        RpTextStyleConfig.defaultDialogue;
    final effectiveThought = thoughtStyle ??
        inheritedPrefs?.thoughtStyle ??
        RpTextStyleConfig.defaultThought;
    return (
      globalFont: effectiveGlobalFont,
      prose: effectiveProse,
      dialogue: effectiveDialogue,
      thought: effectiveThought,
    );
  }

  Widget _buildProseRichText(
    BuildContext context,
    String prose, {
    required bool showStreamingCursor,
    required TextStyle resolvedProseStyle,
    required TextStyle resolvedDialogueStyle,
    required TextStyle resolvedThoughtStyle,
    bool allowTokenCache = true,
  }) {
    final tokens = context.tavernTokens;
    final emphasisStyle = resolvedProseStyle.copyWith(
      fontWeight: FontWeight.w700,
    );

    final List<RpProseToken> parsedTokens;
    if (!allowTokenCache && isStreaming) {
      final split = splitStreamingPrefixForTest(prose);
      if (split.stablePrefix.isNotEmpty) {
        parsedTokens = <RpProseToken>[
          ..._tokenizeProseCached(split.stablePrefix, allowCache: true),
          const RpProseToken('\n\n', RpProseTokenKind.prose),
          ..._tokenizeProseCached(split.activeTail, allowCache: false),
        ];
      } else {
        parsedTokens = _tokenizeProseCached(prose, allowCache: false);
      }
    } else {
      parsedTokens = _tokenizeProseCached(prose, allowCache: allowTokenCache);
    }
    final spans = <InlineSpan>[
      for (final tok in parsedTokens)
        switch (tok.kind) {
          RpProseTokenKind.prose => TextSpan(
              text: tok.text,
              style: resolvedProseStyle,
            ),
          RpProseTokenKind.thought => TextSpan(
              text: tok.text,
              style: resolvedThoughtStyle,
            ),
          RpProseTokenKind.dialogue => TextSpan(
              text: tok.text,
              style: resolvedDialogueStyle,
            ),
          RpProseTokenKind.emphasis => TextSpan(
              text: tok.text,
              style: emphasisStyle,
            ),
        },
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

    // 关键修复：使用 Text.rich + 显式 Locale('zh', 'CN') 替换裸 RichText，
    // 确保正文/对话/内心旁白完全继承注册字形且绝不在 Windows 上触发中日字重分裂。
    return Text.rich(
      TextSpan(style: resolvedProseStyle, children: spans),
      locale: const Locale('zh', 'CN'),
    );
  }

  Widget _buildProseBlockWithImages(
    BuildContext context,
    String prose, {
    required bool showStreamingCursor,
    required TextStyle resolvedProseStyle,
    required TextStyle resolvedDialogueStyle,
    required TextStyle resolvedThoughtStyle,
    bool allowTokenCache = true,
  }) {
    if (!prose.contains('![')) {
      return _buildProseRichText(
        context,
        prose,
        showStreamingCursor: showStreamingCursor,
        resolvedProseStyle: resolvedProseStyle,
        resolvedDialogueStyle: resolvedDialogueStyle,
        resolvedThoughtStyle: resolvedThoughtStyle,
        allowTokenCache: allowTokenCache,
      );
    }

    final matches = _markdownImageRe.allMatches(prose).toList();
    if (matches.isEmpty) {
      return _buildProseRichText(
        context,
        prose,
        showStreamingCursor: showStreamingCursor,
        resolvedProseStyle: resolvedProseStyle,
        resolvedDialogueStyle: resolvedDialogueStyle,
        resolvedThoughtStyle: resolvedThoughtStyle,
        allowTokenCache: allowTokenCache,
      );
    }

    final children = <Widget>[];
    var cursor = 0;
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      if (m.start > cursor) {
        final chunk = prose.substring(cursor, m.start).trim();
        if (chunk.isNotEmpty) {
          children.add(
            _buildProseRichText(
              context,
              chunk,
              showStreamingCursor: false,
              resolvedProseStyle: resolvedProseStyle,
              resolvedDialogueStyle: resolvedDialogueStyle,
              resolvedThoughtStyle: resolvedThoughtStyle,
              allowTokenCache: allowTokenCache,
            ),
          );
        }
      }
      final safeUrl = _sanitizeInlineImageUrl(m.group(2) ?? '');
      if (safeUrl.isNotEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: _RpInlineImageCard(
              image: RpInlineImage(
                url: safeUrl,
                alt: (m.group(1) ?? '').trim(),
              ),
              maxHeight: 360,
            ),
          ),
        );
      }
      cursor = m.end;
    }
    if (cursor < prose.length) {
      final tail = prose.substring(cursor).trim();
      if (tail.isNotEmpty) {
        children.add(
          _buildProseRichText(
            context,
            tail,
            showStreamingCursor: showStreamingCursor,
            resolvedProseStyle: resolvedProseStyle,
            resolvedDialogueStyle: resolvedDialogueStyle,
            resolvedThoughtStyle: resolvedThoughtStyle,
            allowTokenCache: allowTokenCache,
          ),
        );
      }
    }

    if (children.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          children[i],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: tavernFontVersionNotifier,
      builder: (context, _, __) {
        final tokens = context.tavernTokens;
        final cfg = _resolveConfigs(context);

        TextStyle applyBubbleLook(TextStyle base, {required bool isDialogue}) {
          if (bubbleTextColorOverride == null && bubbleTextShadows == null) {
            return base;
          }
          // 仅在需要护航（用户自定义了浅/深底色或纯透浮字）且对话未手设专属颜色时覆盖，避免同色隐形
          final shouldOverrideColor = bubbleTextColorOverride != null &&
              (isUserMessage ||
                  !isDialogue ||
                  cfg.dialogue.colorValue == null);
          return base.copyWith(
            color: shouldOverrideColor ? bubbleTextColorOverride : base.color,
            shadows: bubbleTextShadows ?? base.shadows,
          );
        }

        final resolvedProseStyle = applyBubbleLook(
          cfg.prose.resolveTextStyle(
            role: RpTextRole.prose,
            tokens: tokens,
            globalFontPreset: cfg.globalFont,
            lineHeight: lineHeight,
            isUserMessage: isUserMessage,
            fontSizeOverride: proseStyle == null ? fontSize : null,
          ),
          isDialogue: false,
        );
        final resolvedDialogueStyle = applyBubbleLook(
          cfg.dialogue.resolveTextStyle(
            role: RpTextRole.dialogue,
            tokens: tokens,
            globalFontPreset: cfg.globalFont,
            lineHeight: lineHeight,
            isUserMessage: isUserMessage,
          ),
          isDialogue: true,
        );
        final resolvedThoughtStyle = applyBubbleLook(
          cfg.thought.resolveTextStyle(
            role: RpTextRole.thought,
            tokens: tokens,
            globalFontPreset: cfg.globalFont,
            lineHeight: lineHeight,
            isUserMessage: isUserMessage,
          ),
          isDialogue: false,
        );

        // 剥离预设互动选项卡标签（由 ChatMessageItem / GalgameTheaterStage 独立渲染为交互卡片）
        final choiceParsed = (!isUserMessage &&
                (text.contains('<') || text.contains('```')))
            ? PresetChoiceParser.extract(text, isStreaming: isStreaming)
            : null;
        final displayText = choiceParsed?.cleanText ?? text;
        final hasPendingChoices =
            isStreaming && (choiceParsed?.hasPendingChoiceBlock ?? false);

        if (displayText.isEmpty && isStreaming) {
          return Text(
            hasPendingChoices ? '正在生成预设互动选项…' : '正在构思回复…',
            locale: const Locale('zh', 'CN'),
            style: resolvedProseStyle.copyWith(
              color: tokens.secondaryText,
              fontStyle: FontStyle.italic,
            ),
          );
        }

        if (displayText.isEmpty &&
            (choiceParsed?.blocks.isNotEmpty ?? false)) {
          return const SizedBox.shrink();
        }

        Widget wrapPendingChoiceBadge(Widget body) {
          if (!hasPendingChoices) return body;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              body,
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(
                    tokens.isDark ? 0.14 : 0.10,
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(0.32),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 13,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '正在准备预设互动选项…',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }

        // 用户消息或不含任何标签与 Markdown 图片的纯正文走快速路径，零额外开销
        if (isUserMessage ||
            (!displayText.contains('<') && !displayText.contains('!['))) {
          return wrapPendingChoiceBadge(
            _buildProseRichText(
              context,
              displayText,
              showStreamingCursor: isStreaming && !hasPendingChoices,
              resolvedProseStyle: resolvedProseStyle,
              resolvedDialogueStyle: resolvedDialogueStyle,
              resolvedThoughtStyle: resolvedThoughtStyle,
              allowTokenCache: !isStreaming,
            ),
          );
        }

        final streamSplit =
            isStreaming ? splitStreamingPrefixForTest(displayText) : null;
        final stableSegments = streamSplit == null
            ? _parseSegmentsCached(
                displayText,
                allowCache: !isStreaming,
                trimUnclosedTail: isStreaming,
              )
            : (streamSplit.stablePrefix.isNotEmpty
                ? _parseSegmentsCached(
                    streamSplit.stablePrefix,
                    allowCache: true,
                    trimUnclosedTail: false,
                  )
                : const <_RpSegment>[]);
        final tailSegments = streamSplit == null
            ? const <_RpSegment>[]
            : (streamSplit.activeTail.isNotEmpty
                ? _parseSegmentsCached(
                    streamSplit.activeTail,
                    allowCache: false,
                    trimUnclosedTail: true,
                  )
                : const <_RpSegment>[]);
        final segments = <_RpSegment>[...stableSegments, ...tailSegments];
        final stableSegmentCount = stableSegments.length;
        if (segments.isEmpty) {
          if (isStreaming) {
            return Text(
              hasPendingChoices ? '正在生成预设互动选项…' : '正在构思回复…',
              locale: const Locale('zh', 'CN'),
              style: resolvedProseStyle.copyWith(
                color: tokens.secondaryText,
                fontStyle: FontStyle.italic,
              ),
            );
          }
          return _buildProseRichText(
            context,
            displayText,
            showStreamingCursor: false,
            resolvedProseStyle: resolvedProseStyle,
            resolvedDialogueStyle: resolvedDialogueStyle,
            resolvedThoughtStyle: resolvedThoughtStyle,
          );
        }

        return wrapPendingChoiceBadge(
          ClipRect(
            child: AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < segments.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    if (segments[i].isCollapsible)
                      _CollapsibleRpBlock(
                        key: ValueKey('rp_fold_${i}_${segments[i].title}'),
                        title: segments[i].title!,
                        body: segments[i].content,
                        fontSize: (resolvedProseStyle.fontSize! - 2.0)
                            .clamp(12.0, 15.5),
                        isStreamingPending: segments[i].isStreamingPending,
                      )
                    else
                      KeyedSubtree(
                        key: ValueKey('rp_prose_$i'),
                        child: _buildProseBlockWithImages(
                          context,
                          segments[i].content,
                          showStreamingCursor: isStreaming &&
                              !hasPendingChoices &&
                              i == segments.length - 1,
                          resolvedProseStyle: resolvedProseStyle,
                          resolvedDialogueStyle: resolvedDialogueStyle,
                          resolvedThoughtStyle: resolvedThoughtStyle,
                          allowTokenCache:
                              !isStreaming || i < stableSegmentCount,
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RpSegment {
  const _RpSegment._({
    required this.isCollapsible,
    required this.content,
    this.title,
    this.isStreamingPending = false,
  });

  factory _RpSegment.prose(String text) => _RpSegment._(
        isCollapsible: false,
        content: text,
      );

  factory _RpSegment.collapsible({
    required String title,
    required String body,
    bool isStreamingPending = false,
  }) =>
      _RpSegment._(
        isCollapsible: true,
        title: title,
        content: body,
        isStreamingPending: isStreamingPending,
      );

  final bool isCollapsible;
  final String content;
  final String? title;
  final bool isStreamingPending;
}

/// 预设 / 角色卡内嵌折叠块卡片（默认收起；支持状态栏自带立绘图文并排展示与点击查看大图）
class _CollapsibleRpBlock extends StatefulWidget {
  const _CollapsibleRpBlock({
    super.key,
    required this.title,
    required this.body,
    required this.fontSize,
    this.isStreamingPending = false,
  });

  final String title;
  final String body;
  final double fontSize;
  final bool isStreamingPending;

  @override
  State<_CollapsibleRpBlock> createState() => _CollapsibleRpBlockState();
}

class _CollapsibleRpBlockState extends State<_CollapsibleRpBlock> {
  bool _expanded = false;

  Widget _buildExpandedContent(
    TavernThemeTokens tokens,
    List<RpInlineImage> images,
    String textBody,
  ) {
    final textStyle = TextStyle(
      fontSize: widget.fontSize,
      height: 1.55,
      color: tokens.narrationText,
    );
    if (images.isEmpty) {
      return SelectableText(
        textBody,
        style: textStyle,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final canSideBySide =
            textBody.isNotEmpty && constraints.maxWidth >= 420;
        if (canSideBySide) {
          final portraitW = (constraints.maxWidth * 0.34).clamp(150.0, 224.0);
          return Row(
            key: const Key('rp_fold_side_by_side_layout'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: portraitW,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var idx = 0; idx < images.length; idx++) ...[
                      if (idx > 0) const SizedBox(height: 8),
                      _RpInlineImageCard(
                        image: images[idx],
                        maxHeight: idx == 0 ? 420 : 220,
                        fit: BoxFit.contain,
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                width: 1,
                constraints: const BoxConstraints(minHeight: 120),
                margin: const EdgeInsets.symmetric(horizontal: 12),
                color: tokens.accent.withOpacityCompat(0.24),
              ),
              Expanded(
                child: SelectableText(
                  textBody,
                  style: textStyle,
                ),
              ),
            ],
          );
        }

        return Column(
          key: const Key('rp_fold_stacked_layout'),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var idx = 0; idx < images.length; idx++) ...[
              if (idx > 0) const SizedBox(height: 8),
              Center(
                child: _RpInlineImageCard(
                  image: images[idx],
                  maxHeight: 340,
                  fit: BoxFit.contain,
                ),
              ),
            ],
            if (textBody.isNotEmpty) ...[
              const SizedBox(height: 10),
              SelectableText(
                textBody,
                style: textStyle,
              ),
            ],
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDesktop = isDesktopTavernLayout(context);
    final extracted = RichRpText.extractInlineImages(widget.body);
    final hasImages = extracted.images.isNotEmpty;

    return Container(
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
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _expanded = !_expanded),
            child: Row(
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
                if (hasImages) ...[
                  const SizedBox(width: 6),
                  Container(
                    key: const Key('rp_fold_has_image_badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5.5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.accent.withOpacityCompat(0.16),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.photo_outlined,
                          size: 11.5,
                          color: tokens.accent,
                        ),
                        const SizedBox(width: 2.5),
                        Text(
                          extracted.images.length > 1
                              ? '${extracted.images.length}图'
                              : '立绘',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Text(
                  _expanded
                      ? '收起'
                      : (widget.isStreamingPending ? '生成中 · 展开' : '展开'),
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
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 200),
            sizeCurve: Curves.easeOutCubic,
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: _expanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _buildExpandedContent(
                      tokens,
                      extracted.images,
                      extracted.text,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// 状态栏 / 正文内嵌图片渲染卡：
/// - 支持 data:image/*、站内 /uploads/ 与外部图床 URL；
/// - 外部图床自动优先走服务端安全图床代理（绕过 Flutter Web CORS / 防盗链 / 跨境直连超时），失败自动回退直连；
/// - 点击支持全屏双指缩放查看完整立绘。
class _RpInlineImageCard extends StatefulWidget {
  const _RpInlineImageCard({
    required this.image,
    this.maxHeight = 360,
    this.fit = BoxFit.contain,
  });

  final RpInlineImage image;
  final double maxHeight;
  final BoxFit fit;

  @override
  State<_RpInlineImageCard> createState() => _RpInlineImageCardState();
}

class _RpInlineImageCardState extends State<_RpInlineImageCard> {
  bool _fallbackToDirect = false;
  bool _failedAll = false;
  int _retryNonce = 0;

  bool get _isExternalHttp {
    final low = widget.image.url.toLowerCase();
    return low.startsWith('https://') || low.startsWith('http://');
  }

  bool get _shouldUseProxy =>
      _isExternalHttp &&
      !_fallbackToDirect &&
      TavernApiClient.instance.hasToken &&
      TavernApiClient.instance.baseUrl.isNotEmpty;

  String _resolvedNetworkUrl() {
    final raw = widget.image.url;
    if (raw.startsWith('/uploads/') || raw.startsWith('/official-media/')) {
      return '${TavernApiClient.instance.baseUrl}$raw';
    }
    if (_shouldUseProxy) {
      final token = TavernApiClient.instance.accessToken ?? '';
      return '${TavernApiClient.instance.baseUrl}/api/media/card-image-proxy'
          '?url=${Uri.encodeQueryComponent(raw)}'
          '&token=${Uri.encodeQueryComponent(token)}'
          '${_retryNonce > 0 ? '&_r=$_retryNonce' : ''}';
    }
    return raw;
  }

  Uint8List? _tryDecodeDataUri(String dataUri) {
    final comma = dataUri.indexOf(',');
    if (comma == -1) return null;
    try {
      return base64Decode(dataUri.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }

  void _openLightbox(BuildContext context, Widget imageWidget) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacityCompat(0.86),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(
          alignment: Alignment.center,
          children: [
            InteractiveViewer(
              minScale: 0.7,
              maxScale: 4.5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: imageWidget,
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: Colors.black.withOpacityCompat(0.62),
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final rawUrl = widget.image.url;

    if (rawUrl.toLowerCase().startsWith('data:image/')) {
      final bytes = _tryDecodeDataUri(rawUrl);
      if (bytes == null || bytes.isEmpty) {
        return const SizedBox.shrink();
      }
      final memImg = Image.memory(
        bytes,
        key: Key('rp_inline_img_mem_${rawUrl.hashCode}'),
        fit: widget.fit,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
      );
      return _wrapFrame(
        context,
        tokens,
        child: memImg,
        onTap: () => _openLightbox(
          context,
          Image.memory(bytes, fit: BoxFit.contain),
        ),
      );
    }

    if (_failedAll) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: tokens.surfaceElevated.withOpacityCompat(0.70),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: tokens.glassBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 15,
              color: tokens.secondaryText,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                widget.image.alt.isNotEmpty
                    ? '图片加载失败（${widget.image.alt}）'
                    : '外链状态栏图片暂时无法加载',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () => setState(() {
                _failedAll = false;
                _fallbackToDirect = false;
                _retryNonce++;
              }),
              child: const Text('重试', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
      );
    }

    final targetUrl = _resolvedNetworkUrl();
    final netImg = Image.network(
      targetUrl,
      key: ValueKey('rp_inline_net_${targetUrl}_$_retryNonce'),
      fit: widget.fit,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return Container(
          height: 180,
          width: double.infinity,
          alignment: Alignment.center,
          color: tokens.isDark
              ? Colors.white.withOpacityCompat(0.04)
              : Colors.black.withOpacityCompat(0.04),
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: progress.expectedTotalBytes != null &&
                      progress.expectedTotalBytes! > 0
                  ? progress.cumulativeBytesLoaded /
                      progress.expectedTotalBytes!
                  : null,
              color: tokens.accent,
            ),
          ),
        );
      },
      errorBuilder: (_, __, ___) {
        if (_shouldUseProxy) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_fallbackToDirect) {
              setState(() => _fallbackToDirect = true);
            }
          });
          return const SizedBox(height: 80);
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_failedAll) {
            setState(() => _failedAll = true);
          }
        });
        return const SizedBox(height: 36);
      },
    );

    return _wrapFrame(
      context,
      tokens,
      child: netImg,
      onTap: () => _openLightbox(
        context,
        Image.network(targetUrl, fit: BoxFit.contain),
      ),
    );
  }

  Widget _wrapFrame(
    BuildContext context,
    TavernThemeTokens tokens, {
    required Widget child,
    required VoidCallback onTap,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(
              decoration: BoxDecoration(
                color: tokens.isDark
                    ? Colors.white.withOpacityCompat(0.05)
                    : Colors.black.withOpacityCompat(0.03),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: tokens.accent.withOpacityCompat(0.22),
                  width: 0.8,
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
