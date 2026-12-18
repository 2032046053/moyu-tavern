import 'package:flutter/material.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 气泡文字自适应护航结果
class ResolvedBubbleTextLook {
  const ResolvedBubbleTextLook({
    this.textColorOverride,
    this.textShadows,
    required this.isLightBubble,
    required this.isTransparentFloat,
  });

  /// 为 null 时沿用主题 / 三元 RP 字体默认色；非 null 时强护航防同色隐形
  final Color? textColorOverride;

  /// 纯透明 / 超低不透明度气泡下的柔和双层护眼微阴影
  final List<Shadow>? textShadows;

  /// 气泡实体视觉是否偏浅色
  final bool isLightBubble;

  /// 是否处于纯透明 / 超高透浮字态
  final bool isTransparentFloat;
}

/// 墨屿酒馆统一高定消息气泡渲染容器：
/// - 彻底告别沉闷死板的纯色矩形，支持柔光渐层、水光高光带、微光/极光描边、三类轮廓形态；
/// - 自己气泡与角色气泡完全独立可调，支持 0% 全透明浮字（自动启护眼微阴影防字糊）；
/// - 无论深色还是浅色主题，选奶白/浅粉/深黑气泡均自动高对比文字护航。
class TavernStyledBubbleContainer extends StatelessWidget {
  const TavernStyledBubbleContainer({
    super.key,
    required this.style,
    required this.isUser,
    required this.accentColor,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    this.immersiveCard = false,
  });

  final ChatBubbleSideStyle style;
  final bool isUser;
  final Color accentColor;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool immersiveCard;

  /// 计算气泡实际主底色（未乘 opacity 前的基色）
  static Color resolveBaseColor({
    required ChatBubbleSideStyle style,
    required bool isUser,
    required Color accentColor,
    required TavernThemeTokens tokens,
  }) {
    if (style.colorValue != null) {
      return Color(style.colorValue!);
    }
    if (isUser) {
      return Color.alphaBlend(
        accentColor.withOpacityCompat(0.84),
        tokens.userBubbleBg,
      );
    }
    if (tokens.isDark) {
      return Color.alphaBlend(
        accentColor.withOpacityCompat(0.08),
        const Color(0xFF15192A),
      );
    }
    return const Color(0xFFFFFCF9);
  }

  /// 计算气泡可选渐变终点色
  static Color? resolveGradientEndColor({
    required ChatBubbleSideStyle style,
    required bool isUser,
    required Color accentColor,
    required TavernThemeTokens tokens,
  }) {
    if (style.gradientEndColorValue != null) {
      return Color(style.gradientEndColorValue!);
    }
    // 跟随主题时的「我的气泡」默认赋予精致柔和双色微渐变，比纯实心色块更有质感
    if (style.colorValue == null && isUser) {
      return Color.lerp(accentColor, tokens.secondaryAccent, 0.36);
    }
    return null;
  }

  /// 计算气泡文字自动高对比配色与纯透浮字护眼阴影
  static ResolvedBubbleTextLook resolveTextLook({
    required ChatBubbleSideStyle style,
    required bool isUser,
    required Color accentColor,
    required TavernThemeTokens tokens,
    bool companionMode = false,
  }) {
    final baseColor = resolveBaseColor(
      style: style,
      isUser: isUser,
      accentColor: accentColor,
      tokens: tokens,
    );
    final lum = baseColor.computeLuminance();
    final isLight = lum > 0.56;
    final isTransparentFloat = style.opacity <= 0.24;

    if (companionMode) {
      // 伴侣立绘直接位于气泡下方，半透时增加与字色相反的柔边；
      // 亮度阈值取 0.48，使樱花粉/落霞珊瑚等中明度彩泡稳用高质感白字，奶白/浅粉/冰蓝等浅泡稳用深炭字。
      final end = resolveGradientEndColor(
        style: style,
        isUser: isUser,
        accentColor: accentColor,
        tokens: tokens,
      );
      final middle = Color.lerp(baseColor, end ?? baseColor, 0.5)!;
      final light = middle.computeLuminance() > 0.48;
      final text = style.textColorValue != null
          ? Color(style.textColorValue!)
          : (light && !isTransparentFloat
              ? const Color(0xFF1A1E2B)
              : Colors.white);
      final darkText = text.computeLuminance() < 0.25;
      return ResolvedBubbleTextLook(
        textColorOverride: text,
        textShadows: style.opacity >= 0.8 && darkText == light
            ? null
            : darkText
                ? const [
                    Shadow(color: Colors.white, blurRadius: 3),
                    Shadow(color: Colors.white70, blurRadius: 7),
                  ]
                : _floatTextShadows,
        isLightBubble: light,
        isTransparentFloat: isTransparentFloat,
      );
    }

    if (style.textColorValue != null) {
      return ResolvedBubbleTextLook(
        textColorOverride: Color(style.textColorValue!),
        textShadows: isTransparentFloat ? _floatTextShadows : null,
        isLightBubble: isLight,
        isTransparentFloat: isTransparentFloat,
      );
    }

    if (isTransparentFloat) {
      // 纯透明或超高透时，直接悬浮在高清立绘之上：白色字 + 细腻双层暗影最耐看且永不丢清晰度
      return ResolvedBubbleTextLook(
        textColorOverride: const Color(0xFFFDFDFF),
        textShadows: _floatTextShadows,
        isLightBubble: false,
        isTransparentFloat: true,
      );
    }

    if (isUser) {
      return ResolvedBubbleTextLook(
        textColorOverride:
            isLight ? const Color(0xFF1F2329) : const Color(0xFFFFFFFF),
        textShadows: null,
        isLightBubble: isLight,
        isTransparentFloat: false,
      );
    }

    // 角色气泡：当用户显式把气泡设为浅奶白/浅粉等亮底色而当前是暗色主题时，自动切深炭字；反之亦然
    if (isLight && tokens.isDark) {
      return const ResolvedBubbleTextLook(
        textColorOverride: Color(0xFF1E222B),
        textShadows: null,
        isLightBubble: true,
        isTransparentFloat: false,
      );
    }
    if (!isLight && !tokens.isDark) {
      return const ResolvedBubbleTextLook(
        textColorOverride: Color(0xFFF5F7FB),
        textShadows: null,
        isLightBubble: false,
        isTransparentFloat: false,
      );
    }
    return ResolvedBubbleTextLook(
      textColorOverride: null,
      textShadows: null,
      isLightBubble: isLight,
      isTransparentFloat: false,
    );
  }

  static const List<Shadow> _floatTextShadows = <Shadow>[
    Shadow(
      blurRadius: 6,
      color: Color(0xCC000000),
      offset: Offset(0, 1.2),
    ),
    Shadow(
      blurRadius: 15,
      color: Color(0x80000000),
      offset: Offset(0, 2),
    ),
  ];

  BorderRadius _resolveBorderRadius() {
    final r = style.radius.clamp(8.0, 26.0);
    if (immersiveCard) {
      return BorderRadius.circular(r);
    }
    switch (style.tailStyle) {
      case BubbleTailStyle.pill:
        return BorderRadius.circular(r);
      case BubbleTailStyle.dialogue:
        final sharp = (r * 0.34).clamp(5.0, 9.0);
        return BorderRadius.only(
          topLeft: Radius.circular(isUser ? r : sharp),
          topRight: Radius.circular(isUser ? sharp : r),
          bottomLeft: Radius.circular(r),
          bottomRight: Radius.circular(r),
        );
      case BubbleTailStyle.editorial:
        final er = (r * 0.72).clamp(8.0, 18.0);
        return BorderRadius.circular(er);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final radius = _resolveBorderRadius();
    final opacity = style.opacity.clamp(0.0, 1.0);
    final isPureTransparent = opacity <= 0.01;
    final baseColor = resolveBaseColor(
      style: style,
      isUser: isUser,
      accentColor: accentColor,
      tokens: tokens,
    );
    final endColor = resolveGradientEndColor(
      style: style,
      isUser: isUser,
      accentColor: accentColor,
      tokens: tokens,
    );
    final isLight = baseColor.computeLuminance() > 0.56;

    // 边框配色
    Border? border;
    if (style.borderMode != BubbleBorderMode.none &&
        (!isPureTransparent || style.borderMode == BubbleBorderMode.luminous)) {
      switch (style.borderMode) {
        case BubbleBorderMode.none:
          border = null;
        case BubbleBorderMode.hairline:
          border = Border.all(
            color: isLight
                ? Colors.white.withOpacityCompat(0.68)
                : Colors.white.withOpacityCompat(isUser ? 0.22 : 0.14),
            width: 0.9,
          );
        case BubbleBorderMode.luminous:
          border = Border.all(
            color: (isUser ? Colors.white : accentColor).withOpacityCompat(
              isPureTransparent ? 0.42 : (isUser ? 0.45 : 0.50),
            ),
            width: 1.25,
          );
      }
    }

    // 投影配色（纯透明时绝不留灰黑阴影块，保持画质纯净）
    List<BoxShadow>? shadows;
    if (!isPureTransparent && style.shadowMode != BubbleShadowMode.none) {
      final shadowScale = opacity.clamp(0.15, 1.0);
      switch (style.shadowMode) {
        case BubbleShadowMode.none:
          shadows = null;
        case BubbleShadowMode.soft:
          shadows = [
            BoxShadow(
              color: Colors.black.withOpacityCompat(
                (isLight ? 0.10 : 0.20) * shadowScale,
              ),
              blurRadius: 16,
              offset: const Offset(0, 6),
              spreadRadius: -2,
            ),
          ];
        case BubbleShadowMode.glow:
          final glowTint = isUser ? baseColor : accentColor;
          shadows = [
            BoxShadow(
              color: glowTint.withOpacityCompat(0.24 * shadowScale),
              blurRadius: 18,
              offset: const Offset(0, 5),
              spreadRadius: -2,
            ),
            BoxShadow(
              color: Colors.black.withOpacityCompat(0.12 * shadowScale),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ];
      }
    }

    final decoration = BoxDecoration(
      color: isPureTransparent
          ? Colors.transparent
          : (endColor == null ? baseColor.withOpacityCompat(opacity) : null),
      gradient: (!isPureTransparent && endColor != null)
          ? LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                baseColor.withOpacityCompat(opacity),
                endColor.withOpacityCompat(opacity),
              ],
            )
          : null,
      borderRadius: radius,
      border: border,
      boxShadow: shadows,
    );

    final showGloss = style.enableGloss && opacity > 0.10;
    final showEditorialAccent =
        style.tailStyle == BubbleTailStyle.editorial && !isPureTransparent;

    if (!showGloss && !showEditorialAccent) {
      return Container(
        decoration: decoration,
        padding: padding,
        child: child,
      );
    }

    return Container(
      decoration: decoration,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          // 顶部细腻水光反射柔光（让气泡像琉璃/奶冻一样温润通透）
          if (showGloss)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 22,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withOpacityCompat(
                          (isLight ? 0.44 : 0.15) * opacity.clamp(0.25, 1.0),
                        ),
                        Colors.white.withOpacityCompat(0.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // 轻奢杂志卡片侧缘精致色条
          if (showEditorialAccent)
            Positioned(
              top: 10,
              bottom: 10,
              left: isUser ? null : 0,
              right: isUser ? 0 : null,
              width: 2.6,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: (isUser ? Colors.white : accentColor)
                        .withOpacityCompat(0.75),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
            ),
          Padding(
            padding: padding,
            child: child,
          ),
        ],
      ),
    );
  }
}
