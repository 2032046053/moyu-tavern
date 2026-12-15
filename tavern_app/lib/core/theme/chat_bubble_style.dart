import 'package:flutter/material.dart';

/// 气泡轮廓形态
enum BubbleTailStyle {
  pill('软萌圆角'),
  dialogue('轻尖对话'),
  editorial('轻奢卡片');

  const BubbleTailStyle(this.label);
  final String label;

  static BubbleTailStyle fromKey(String? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return BubbleTailStyle.pill;
  }
}

/// 气泡描边风格
enum BubbleBorderMode {
  none('无边框'),
  hairline('微光细边'),
  luminous('极光描边');

  const BubbleBorderMode(this.label);
  final String label;

  static BubbleBorderMode fromKey(String? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return BubbleBorderMode.hairline;
  }
}

/// 气泡投影光晕
enum BubbleShadowMode {
  none('平面轻盈'),
  soft('柔光悬浮'),
  glow('主题微光');

  const BubbleShadowMode(this.label);
  final String label;

  static BubbleShadowMode fromKey(String? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return BubbleShadowMode.soft;
  }
}

/// 单侧消息气泡独立配置（「我的气泡」与「角色气泡」完全独立可调）
@immutable
class ChatBubbleSideStyle {
  const ChatBubbleSideStyle({
    this.colorValue,
    this.gradientEndColorValue,
    this.opacity = 0.72,
    this.radius = 18.0,
    this.tailStyle = BubbleTailStyle.pill,
    this.borderMode = BubbleBorderMode.hairline,
    this.shadowMode = BubbleShadowMode.soft,
    this.enableGloss = true,
    this.textColorValue,
  });

  /// 气泡底色 ARGB 值；为 null 表示自动跟随当前主题/角色主色调
  final int? colorValue;

  /// 可选渐变终点色 ARGB 值；非 null 时呈现柔和双色丝绒渐变
  final int? gradientEndColorValue;

  /// 气泡背景不透明度：0.0（纯透明无底框，直看立绘）~ 1.0（纯色）
  final double opacity;

  /// 气泡圆角半径：8.0 ~ 26.0
  final double radius;

  /// 气泡圆角轮廓样式
  final BubbleTailStyle tailStyle;

  /// 描边质感
  final BubbleBorderMode borderMode;

  /// 阴影光晕
  final BubbleShadowMode shadowMode;

  /// 顶部细腻水光高光反射带
  final bool enableGloss;

  /// 可选文字颜色覆盖；为 null 时根据底色与透明度智能匹配高对比文字色
  final int? textColorValue;

  bool get isPureTransparent => opacity <= 0.02;

  ChatBubbleSideStyle copyWith({
    int? colorValue,
    bool clearColor = false,
    int? gradientEndColorValue,
    bool clearGradientEnd = false,
    double? opacity,
    double? radius,
    BubbleTailStyle? tailStyle,
    BubbleBorderMode? borderMode,
    BubbleShadowMode? shadowMode,
    bool? enableGloss,
    int? textColorValue,
    bool clearTextColor = false,
  }) {
    return ChatBubbleSideStyle(
      colorValue: clearColor ? null : (colorValue ?? this.colorValue),
      gradientEndColorValue: clearGradientEnd
          ? null
          : (gradientEndColorValue ?? this.gradientEndColorValue),
      opacity: (opacity ?? this.opacity).clamp(0.0, 1.0),
      radius: (radius ?? this.radius).clamp(8.0, 26.0),
      tailStyle: tailStyle ?? this.tailStyle,
      borderMode: borderMode ?? this.borderMode,
      shadowMode: shadowMode ?? this.shadowMode,
      enableGloss: enableGloss ?? this.enableGloss,
      textColorValue:
          clearTextColor ? null : (textColorValue ?? this.textColorValue),
    );
  }

  Map<String, dynamic> toJson() => {
        'colorValue': colorValue,
        'gradientEndColorValue': gradientEndColorValue,
        'opacity': opacity,
        'radius': radius,
        'tailStyle': tailStyle.name,
        'borderMode': borderMode.name,
        'shadowMode': shadowMode.name,
        'enableGloss': enableGloss,
        'textColorValue': textColorValue,
      };

  factory ChatBubbleSideStyle.fromJson(
    dynamic raw, {
    required ChatBubbleSideStyle fallback,
  }) {
    if (raw is! Map) return fallback;
    final map = Map<String, dynamic>.from(raw);
    int? parseInt(dynamic v) => v is num ? v.toInt() : null;
    double parseDouble(dynamic v, double fb) =>
        v is num && v.isFinite ? v.toDouble() : fb;
    return ChatBubbleSideStyle(
      colorValue: map.containsKey('colorValue')
          ? parseInt(map['colorValue'])
          : fallback.colorValue,
      gradientEndColorValue: map.containsKey('gradientEndColorValue')
          ? parseInt(map['gradientEndColorValue'])
          : fallback.gradientEndColorValue,
      opacity: parseDouble(map['opacity'], fallback.opacity).clamp(0.0, 1.0),
      radius: parseDouble(map['radius'], fallback.radius).clamp(8.0, 26.0),
      tailStyle: map['tailStyle'] is String
          ? BubbleTailStyle.fromKey(map['tailStyle'] as String)
          : fallback.tailStyle,
      borderMode: map['borderMode'] is String
          ? BubbleBorderMode.fromKey(map['borderMode'] as String)
          : fallback.borderMode,
      shadowMode: map['shadowMode'] is String
          ? BubbleShadowMode.fromKey(map['shadowMode'] as String)
          : fallback.shadowMode,
      enableGloss: map['enableGloss'] is bool
          ? map['enableGloss'] as bool
          : fallback.enableGloss,
      textColorValue: map.containsKey('textColorValue')
          ? parseInt(map['textColorValue'])
          : fallback.textColorValue,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ChatBubbleSideStyle &&
        other.colorValue == colorValue &&
        other.gradientEndColorValue == gradientEndColorValue &&
        (other.opacity - opacity).abs() < 0.001 &&
        (other.radius - radius).abs() < 0.05 &&
        other.tailStyle == tailStyle &&
        other.borderMode == borderMode &&
        other.shadowMode == shadowMode &&
        other.enableGloss == enableGloss &&
        other.textColorValue == textColorValue;
  }

  @override
  int get hashCode => Object.hash(
        colorValue,
        gradientEndColorValue,
        opacity.toStringAsFixed(3),
        radius.toStringAsFixed(1),
        tailStyle,
        borderMode,
        shadowMode,
        enableGloss,
        textColorValue,
      );
}

/// 气泡定制精选色板项
class BubbleColorSwatchOption {
  const BubbleColorSwatchOption({
    required this.label,
    required this.colorValue,
    this.gradientEndColorValue,
    required this.previewColor,
  });

  final String label;
  final int? colorValue; // null = 跟随主题/角色色
  final int? gradientEndColorValue;
  final Color previewColor;
}

/// 高定预设方案（同时配对「角色气泡」与「我的气泡」）
class ChatBubbleStylePreset {
  const ChatBubbleStylePreset({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.emoji,
    required this.userBubble,
    required this.aiBubble,
    this.recommendedStageOpacity,
    this.recommendedBackdropDim,
  });

  final String id;
  final String label;
  final String subtitle;
  final String emoji;
  final ChatBubbleSideStyle userBubble;
  final ChatBubbleSideStyle aiBubble;
  final double? recommendedStageOpacity;
  final double? recommendedBackdropDim;

  static const ChatBubbleStylePreset frostedMist = ChatBubbleStylePreset(
    id: 'frosted_mist',
    label: '晨雾柔纱',
    subtitle: '清透柔和毛玻璃，百搭耐看',
    emoji: '🫧',
    userBubble: ChatBubbleSideStyle(
      colorValue: null,
      opacity: 0.82,
      radius: 19,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.glow,
      enableGloss: true,
    ),
    aiBubble: ChatBubbleSideStyle(
      colorValue: null,
      opacity: 0.64,
      radius: 19,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
  );

  static const ChatBubbleStylePreset creamCompanion = ChatBubbleStylePreset(
    id: 'cream_companion',
    label: '奶油半透',
    subtitle: '奶白温润 + 雾青雅致，高颜值伴侣风',
    emoji: '🥛',
    userBubble: ChatBubbleSideStyle(
      colorValue: 0xFF3E6576,
      gradientEndColorValue: 0xFF4F7B8C,
      opacity: 0.86,
      radius: 18,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
    aiBubble: ChatBubbleSideStyle(
      colorValue: 0xFFFFFBF7,
      opacity: 0.86,
      radius: 18,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
  );

  static const ChatBubbleStylePreset crystalGlass = ChatBubbleStylePreset(
    id: 'crystal_glass',
    label: '水光琉璃',
    subtitle: '高透水光玻璃 + 极光微边，清晰透视立绘',
    emoji: '💎',
    userBubble: ChatBubbleSideStyle(
      colorValue: 0xFF6366F1,
      gradientEndColorValue: 0xFFEC4899,
      opacity: 0.36,
      radius: 20,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.luminous,
      shadowMode: BubbleShadowMode.glow,
      enableGloss: true,
    ),
    aiBubble: ChatBubbleSideStyle(
      colorValue: 0xFF141828,
      opacity: 0.30,
      radius: 20,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.luminous,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
    recommendedStageOpacity: 0.0,
    recommendedBackdropDim: 0.10,
  );

  static const ChatBubbleStylePreset sakuraVelvet = ChatBubbleStylePreset(
    id: 'sakura_velvet',
    label: '樱花奶芙',
    subtitle: '柔粉白雾 + 樱绯渐变，甜美二次元',
    emoji: '🌸',
    userBubble: ChatBubbleSideStyle(
      colorValue: 0xFFFB7299,
      gradientEndColorValue: 0xFFF472B6,
      opacity: 0.88,
      radius: 20,
      tailStyle: BubbleTailStyle.dialogue,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.glow,
      enableGloss: true,
    ),
    aiBubble: ChatBubbleSideStyle(
      colorValue: 0xFFFFF2F7,
      opacity: 0.86,
      radius: 20,
      tailStyle: BubbleTailStyle.dialogue,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
  );

  static const ChatBubbleStylePreset auroraNight = ChatBubbleStylePreset(
    id: 'aurora_night',
    label: '星夜极光',
    subtitle: '深空星幕 + 幻紫渐层，沉浸剧场感',
    emoji: '🌌',
    userBubble: ChatBubbleSideStyle(
      colorValue: 0xFF6D5DF6,
      gradientEndColorValue: 0xFFA855F7,
      opacity: 0.86,
      radius: 18,
      tailStyle: BubbleTailStyle.dialogue,
      borderMode: BubbleBorderMode.luminous,
      shadowMode: BubbleShadowMode.glow,
      enableGloss: true,
    ),
    aiBubble: ChatBubbleSideStyle(
      colorValue: 0xFF14192E,
      gradientEndColorValue: 0xFF201A38,
      opacity: 0.72,
      radius: 18,
      tailStyle: BubbleTailStyle.editorial,
      borderMode: BubbleBorderMode.luminous,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
  );

  static const ChatBubbleStylePreset pureFloat = ChatBubbleStylePreset(
    id: 'pure_float',
    label: '纯透浮字',
    subtitle: '0% 透明气泡底，文字优雅浮于立绘之上',
    emoji: '🪄',
    userBubble: ChatBubbleSideStyle(
      colorValue: 0xFFFFFFFF,
      opacity: 0.0,
      radius: 18,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.none,
      shadowMode: BubbleShadowMode.none,
      enableGloss: false,
    ),
    aiBubble: ChatBubbleSideStyle(
      colorValue: 0xFF000000,
      opacity: 0.0,
      radius: 18,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.none,
      shadowMode: BubbleShadowMode.none,
      enableGloss: false,
    ),
    recommendedStageOpacity: 0.0,
    recommendedBackdropDim: 0.0,
  );

  static const List<ChatBubbleStylePreset> catalog = <ChatBubbleStylePreset>[
    frostedMist,
    creamCompanion,
    crystalGlass,
    sakuraVelvet,
    auroraNight,
    pureFloat,
  ];

  static ChatBubbleStylePreset? byId(String id) {
    for (final p in catalog) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// 精选高颜值配色板（同时适配我的气泡与角色气泡）
  static const List<BubbleColorSwatchOption> swatches =
      <BubbleColorSwatchOption>[
    BubbleColorSwatchOption(
      label: '跟随主题',
      colorValue: null,
      previewColor: Color(0xFFFB7299),
    ),
    BubbleColorSwatchOption(
      label: '奶油纯白',
      colorValue: 0xFFFFFBF7,
      previewColor: Color(0xFFFFFBF7),
    ),
    BubbleColorSwatchOption(
      label: '樱粉雾霭',
      colorValue: 0xFFFFEDF4,
      previewColor: Color(0xFFFFEDF4),
    ),
    BubbleColorSwatchOption(
      label: '冰蓝琉璃',
      colorValue: 0xFFE6F4FF,
      previewColor: Color(0xFFE6F4FF),
    ),
    BubbleColorSwatchOption(
      label: '暖杏奶茶',
      colorValue: 0xFFFAF0E4,
      previewColor: Color(0xFFFAF0E4),
    ),
    BubbleColorSwatchOption(
      label: '雾青蓝灰',
      colorValue: 0xFF3E6576,
      gradientEndColorValue: 0xFF4F7B8C,
      previewColor: Color(0xFF467081),
    ),
    BubbleColorSwatchOption(
      label: '鼠尾草绿',
      colorValue: 0xFF3A6B5C,
      gradientEndColorValue: 0xFF4F8776,
      previewColor: Color(0xFF437A69),
    ),
    BubbleColorSwatchOption(
      label: '樱绯渐层',
      colorValue: 0xFFFB7299,
      gradientEndColorValue: 0xFFF472B6,
      previewColor: Color(0xFFF871A8),
    ),
    BubbleColorSwatchOption(
      label: '星海流紫',
      colorValue: 0xFF6D5DF6,
      gradientEndColorValue: 0xFFA855F7,
      previewColor: Color(0xFF8359F7),
    ),
    BubbleColorSwatchOption(
      label: '深海琉璃',
      colorValue: 0xFF1F3A5F,
      gradientEndColorValue: 0xFF2B5282,
      previewColor: Color(0xFF254670),
    ),
    BubbleColorSwatchOption(
      label: '曜石夜幕',
      colorValue: 0xFF141826,
      previewColor: Color(0xFF141826),
    ),
    BubbleColorSwatchOption(
      label: '落霞珊瑚',
      colorValue: 0xFFE86F51,
      gradientEndColorValue: 0xFFF4A261,
      previewColor: Color(0xFFEE8659),
    ),
  ];
}

/// 完整的聊天消息气泡自定义状态（持久化保存，手机/平板/桌面/伴侣通用）
@immutable
class ChatBubbleCustomization {
  const ChatBubbleCustomization({
    this.presetId = 'frosted_mist',
    this.userBubble = const ChatBubbleSideStyle(
      colorValue: null,
      opacity: 0.82,
      radius: 19,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.glow,
      enableGloss: true,
    ),
    this.aiBubble = const ChatBubbleSideStyle(
      colorValue: null,
      opacity: 0.64,
      radius: 19,
      tailStyle: BubbleTailStyle.pill,
      borderMode: BubbleBorderMode.hairline,
      shadowMode: BubbleShadowMode.soft,
      enableGloss: true,
    ),
  });

  static const ChatBubbleCustomization defaultStyle = ChatBubbleCustomization();

  final String presetId;
  final ChatBubbleSideStyle userBubble;
  final ChatBubbleSideStyle aiBubble;

  bool get isDefault => this == defaultStyle;

  String get displayLabel =>
      ChatBubbleStylePreset.byId(presetId)?.label ?? '自定义风格';

  ChatBubbleCustomization copyWith({
    String? presetId,
    ChatBubbleSideStyle? userBubble,
    ChatBubbleSideStyle? aiBubble,
  }) {
    return ChatBubbleCustomization(
      presetId: presetId ?? this.presetId,
      userBubble: userBubble ?? this.userBubble,
      aiBubble: aiBubble ?? this.aiBubble,
    );
  }

  factory ChatBubbleCustomization.fromPreset(ChatBubbleStylePreset preset) {
    return ChatBubbleCustomization(
      presetId: preset.id,
      userBubble: preset.userBubble,
      aiBubble: preset.aiBubble,
    );
  }

  Map<String, dynamic> toJson() => {
        'presetId': presetId,
        'userBubble': userBubble.toJson(),
        'aiBubble': aiBubble.toJson(),
      };

  factory ChatBubbleCustomization.fromJson(dynamic raw) {
    if (raw is! Map) return defaultStyle;
    final map = Map<String, dynamic>.from(raw);
    final presetId = (map['presetId'] ?? 'custom').toString();
    final presetFallback = ChatBubbleStylePreset.byId(presetId);
    return ChatBubbleCustomization(
      presetId: presetId,
      userBubble: ChatBubbleSideStyle.fromJson(
        map['userBubble'],
        fallback: presetFallback?.userBubble ?? defaultStyle.userBubble,
      ),
      aiBubble: ChatBubbleSideStyle.fromJson(
        map['aiBubble'],
        fallback: presetFallback?.aiBubble ?? defaultStyle.aiBubble,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ChatBubbleCustomization &&
        other.presetId == presetId &&
        other.userBubble == userBubble &&
        other.aiBubble == aiBubble;
  }

  @override
  int get hashCode => Object.hash(presetId, userBubble, aiBubble);
}
