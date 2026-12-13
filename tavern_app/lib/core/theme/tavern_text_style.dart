import 'package:flutter/material.dart';
import 'tavern_theme.dart';

/// 聊天剧情三元独立排版角色：正文文本 / 人物对话 / 内心旁白，彼此完全独立可自定义
enum RpTextRole {
  prose,
  dialogue,
  thought,
}

extension RpTextRoleMeta on RpTextRole {
  String get label => switch (this) {
        RpTextRole.prose => '正文文本',
        RpTextRole.dialogue => '人物对话',
        RpTextRole.thought => '内心旁白',
      };

  String get shortLabel => switch (this) {
        RpTextRole.prose => '正文',
        RpTextRole.dialogue => '对话',
        RpTextRole.thought => '内心',
      };

  String get description => switch (this) {
        RpTextRole.prose => '场景描写、动作叙述与常规剧情文字（自动规整 *星号正文*）',
        RpTextRole.dialogue => '「引号」『双引号』“对话” 等角色说出的台词',
        RpTextRole.thought => '(角色：内心独白)、（心理旁白）等括号内心活动与状态栏心声',
      };
}

/// 精细 5 档字重预设
enum RpFontWeightOption {
  light,
  regular,
  medium,
  semiBold,
  bold,
}

extension RpFontWeightOptionMeta on RpFontWeightOption {
  String get label => switch (this) {
        RpFontWeightOption.light => '纤细',
        RpFontWeightOption.regular => '常规',
        RpFontWeightOption.medium => '适中',
        RpFontWeightOption.semiBold => '半粗',
        RpFontWeightOption.bold => '粗体',
      };

  FontWeight get fontWeight => switch (this) {
        RpFontWeightOption.light => FontWeight.w300,
        RpFontWeightOption.regular => FontWeight.w400,
        RpFontWeightOption.medium => FontWeight.w500,
        RpFontWeightOption.semiBold => FontWeight.w600,
        RpFontWeightOption.bold => FontWeight.w700,
      };

  static RpFontWeightOption fromStorageKey(
    String? raw, {
    required RpFontWeightOption fallback,
  }) {
    final clean = raw?.trim() ?? '';
    for (final v in RpFontWeightOption.values) {
      if (v.name == clean) return v;
    }
    return fallback;
  }
}

/// 高定剧情字体调色板条目
@immutable
class RpColorSwatchItem {
  const RpColorSwatchItem(this.name, this.color);

  final String name;
  final Color color;
}

/// 精选 14 款跨浅色/深色主题高辨识度阅读配色（同时支持自由输入任意 #RRGGBB）
const List<RpColorSwatchItem> kRpTypographyColorSwatches = [
  RpColorSwatchItem('炭墨黑', Color(0xFF23252C)),
  RpColorSwatchItem('柔石墨', Color(0xFF4B5563)),
  RpColorSwatchItem('霜雪白', Color(0xFFF5F7FA)),
  RpColorSwatchItem('银雾灰', Color(0xFFCBD5E1)),
  RpColorSwatchItem('绯樱粉', Color(0xFFD9487A)),
  RpColorSwatchItem('玫红焰', Color(0xFFE11D48)),
  RpColorSwatchItem('落霞橘', Color(0xFFEA580C)),
  RpColorSwatchItem('琥珀金', Color(0xFFD97706)),
  RpColorSwatchItem('暖杏金', Color(0xFFF59E0B)),
  RpColorSwatchItem('翡青翠', Color(0xFF059669)),
  RpColorSwatchItem('晴空蓝', Color(0xFF0284C7)),
  RpColorSwatchItem('星穹蓝', Color(0xFF4F46E5)),
  RpColorSwatchItem('幻梦紫', Color(0xFF7C3AED)),
  RpColorSwatchItem('丁香紫', Color(0xFFA855F7)),
];

/// 单类剧情文本（正文 / 对话 / 内心旁白）的完全独立样式配置
@immutable
class RpTextStyleConfig {
  const RpTextStyleConfig({
    this.fontPreset,
    this.colorValue,
    required this.weight,
    required this.fontSize,
    required this.italic,
  });

  /// 默认正文文本：常规字重、正体、清晰易读
  static const RpTextStyleConfig defaultProse = RpTextStyleConfig(
    fontPreset: null,
    colorValue: null,
    weight: RpFontWeightOption.regular,
    fontSize: 15.5,
    italic: false,
  );

  /// 默认人物对话：半粗均匀字重（规避 Windows DirectWrite w500 跨日文字体分裂）、略大半号
  static const RpTextStyleConfig defaultDialogue = RpTextStyleConfig(
    fontPreset: null,
    colorValue: null,
    weight: RpFontWeightOption.semiBold,
    fontSize: 16.0,
    italic: false,
  );

  /// 默认内心旁白：常规均匀字重、柔和斜体、略小半号
  static const RpTextStyleConfig defaultThought = RpTextStyleConfig(
    fontPreset: null,
    colorValue: null,
    weight: RpFontWeightOption.regular,
    fontSize: 15.0,
    italic: true,
  );

  /// 独立指定的字体预设；`null` 表示跟随全局界面字体
  final TavernFontPreset? fontPreset;

  /// 独立指定的 ARGB 颜色值；`null` 表示跟随当前主题的对应色彩
  final int? colorValue;

  /// 字体粗细
  final RpFontWeightOption weight;

  /// 字号（12.0 ~ 24.0）
  final double fontSize;

  /// 风格：false 为正体，true 为斜体
  final bool italic;

  Color? get customColor => colorValue == null ? null : Color(colorValue!);

  RpTextStyleConfig copyWith({
    TavernFontPreset? fontPreset,
    bool clearFontPreset = false,
    int? colorValue,
    bool clearColor = false,
    RpFontWeightOption? weight,
    double? fontSize,
    bool? italic,
  }) {
    return RpTextStyleConfig(
      fontPreset: clearFontPreset ? null : (fontPreset ?? this.fontPreset),
      colorValue: clearColor ? null : (colorValue ?? this.colorValue),
      weight: weight ?? this.weight,
      fontSize: (fontSize ?? this.fontSize).clamp(12.0, 24.0),
      italic: italic ?? this.italic,
    );
  }

  Map<String, dynamic> toJson() => {
        'fontPreset': fontPreset?.name,
        'colorValue': colorValue,
        'weight': weight.name,
        'fontSize': double.parse(fontSize.toStringAsFixed(1)),
        'italic': italic,
      };

  static RpTextStyleConfig fromJson(
    dynamic raw, {
    required RpTextStyleConfig fallback,
  }) {
    if (raw is! Map) return fallback;
    final rawFont = raw['fontPreset']?.toString().trim();
    TavernFontPreset? parsedFont;
    if (rawFont != null && rawFont.isNotEmpty) {
      for (final p in TavernFontPreset.values) {
        if (p.name == rawFont || p.cloudId == rawFont) {
          parsedFont = p;
          break;
        }
      }
    }
    int? parsedColor;
    final rawColor = raw['colorValue'];
    if (rawColor is int) {
      parsedColor = rawColor;
    } else if (rawColor is String) {
      parsedColor = parseHexColorValue(rawColor);
    }
    final rawSize = raw['fontSize'];
    final parsedSize = rawSize is num
        ? rawSize.toDouble().clamp(12.0, 24.0)
        : fallback.fontSize;
    final rawItalic = raw['italic'];
    final parsedItalic = rawItalic is bool ? rawItalic : fallback.italic;
    return RpTextStyleConfig(
      fontPreset: parsedFont,
      colorValue: parsedColor,
      weight: RpFontWeightOptionMeta.fromStorageKey(
        raw['weight']?.toString(),
        fallback: fallback.weight,
      ),
      fontSize: parsedSize,
      italic: parsedItalic,
    );
  }

  /// 解析当前角色实际渲染的 `TextStyle`：
  /// - 强制注入 `fontFamily`、`fontFamilyFallback` 与 `Locale('zh', 'CN')`；
  /// - 从根本上彻底杜绝 Windows DirectWrite 在 `RichText` 丢失字体族时
  ///   将同句汉字分裂为中文细体与日文粗体的「阴阳粗细」现象。
  TextStyle resolveTextStyle({
    required RpTextRole role,
    required TavernThemeTokens tokens,
    required TavernFontPreset globalFontPreset,
    required double lineHeight,
    bool isUserMessage = false,
    double? fontSizeOverride,
  }) {
    final effectivePreset = fontPreset ?? globalFontPreset;
    final defaultColor = switch (role) {
      RpTextRole.prose => isUserMessage ? Colors.white : tokens.primaryText,
      RpTextRole.dialogue =>
        isUserMessage ? Colors.white : tokens.dialogueAccent,
      RpTextRole.thought => isUserMessage
          ? Colors.white.withOpacityCompat(0.86)
          : tokens.narrationText,
    };
    final effectiveColor =
        isUserMessage ? defaultColor : (customColor ?? defaultColor);

    final effectiveSize =
        (fontSizeOverride ?? fontSize).clamp(12.0, 24.0);

    return TextStyle(
      fontFamily: effectivePreset.resolvePrimaryFamily(forProse: true),
      fontFamilyFallback:
          effectivePreset.resolveFallbackFamilies(forProse: true),
      locale: const Locale('zh', 'CN'),
      fontSize: effectiveSize,
      height: lineHeight,
      fontWeight: weight.fontWeight,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      color: effectiveColor,
      letterSpacing: 0.25,
    );
  }

  /// 解析 `#RRGGBB` / `RRGGBB` / `#AARRGGBB` 十六进制颜色字符串
  static int? parseHexColorValue(String raw) {
    var clean = raw.trim().toUpperCase();
    if (clean.startsWith('#')) clean = clean.substring(1);
    if (clean.startsWith('0X')) clean = clean.substring(2);
    if (clean.length == 6) {
      final rgb = int.tryParse(clean, radix: 16);
      if (rgb == null) return null;
      return 0xFF000000 | rgb;
    }
    if (clean.length == 8) {
      return int.tryParse(clean, radix: 16);
    }
    return null;
  }

  /// 格式化为 `#RRGGBB` 展示字符串
  static String formatHexColor(int colorValue) {
    final rgb = colorValue & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).toUpperCase().padLeft(6, '0')}';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is RpTextStyleConfig &&
            other.fontPreset == fontPreset &&
            other.colorValue == colorValue &&
            other.weight == weight &&
            other.fontSize == fontSize &&
            other.italic == italic;
  }

  @override
  int get hashCode =>
      Object.hash(fontPreset, colorValue, weight, fontSize, italic);
}
