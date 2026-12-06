import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 阅读排版模式
enum ReadingMode {
  immersive, // 沉浸小说模式（全宽排版、对话高亮）
  bubble, // 现代气泡模式（半透明毛玻璃气泡）
}

/// 风格预设枚举（默认：立绘氛围毛玻璃）
enum TavernThemePreset {
  animeGlass, // 二次元立绘氛围风（默认）
  midnight, // 深空暗夜
  warmPaper, // 暖纸书卷
}

extension TavernThemePresetMeta on TavernThemePreset {
  String get label => switch (this) {
        TavernThemePreset.animeGlass => '立绘毛玻璃',
        TavernThemePreset.midnight => '深空暗夜',
        TavernThemePreset.warmPaper => '暖纸书卷',
      };

  String get subtitle => switch (this) {
        TavernThemePreset.animeGlass => '全屏角色底衬 · 半透明柔光',
        TavernThemePreset.midnight => '纯粹暗黑 · 低干扰护眼',
        TavernThemePreset.warmPaper => '暖纸质感 · 沉浸书卷排版',
      };
}

/// 颜色透明度兼容扩展（兼容所有 Flutter 3.x 版本，无弃用警告）
extension ColorAlphaCompat on Color {
  Color withOpacityCompat(double opacity) {
    final clamped = opacity.clamp(0.0, 1.0);
    return withAlpha((clamped * 255).round());
  }
}

/// 全局外观与操控偏好状态
@immutable
class UiPreferences {
  const UiPreferences({
    this.preset = TavernThemePreset.animeGlass,
    this.readingMode = ReadingMode.immersive,
    this.fontSize = 15.5,
    this.lineHeight = 1.68,
    this.backdropDim = 0.52, // 立绘底图压暗强度
    this.glassBlur = 16.0, // 毛玻璃模糊半径
  });

  final TavernThemePreset preset;
  final ReadingMode readingMode;
  final double fontSize;
  final double lineHeight;
  final double backdropDim;
  final double glassBlur;

  UiPreferences copyWith({
    TavernThemePreset? preset,
    ReadingMode? readingMode,
    double? fontSize,
    double? lineHeight,
    double? backdropDim,
    double? glassBlur,
  }) {
    return UiPreferences(
      preset: preset ?? this.preset,
      readingMode: readingMode ?? this.readingMode,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      backdropDim: backdropDim ?? this.backdropDim,
      glassBlur: glassBlur ?? this.glassBlur,
    );
  }
}

class UiPreferencesNotifier extends Notifier<UiPreferences> {
  @override
  UiPreferences build() => const UiPreferences();

  void setPreset(TavernThemePreset preset) =>
      state = state.copyWith(preset: preset);

  void setReadingMode(ReadingMode mode) =>
      state = state.copyWith(readingMode: mode);

  void setFontSize(double size) =>
      state = state.copyWith(fontSize: size.clamp(13.0, 21.0));

  void setBackdropDim(double dim) =>
      state = state.copyWith(backdropDim: dim.clamp(0.15, 0.85));

  void setGlassBlur(double blur) =>
      state = state.copyWith(glassBlur: blur.clamp(4.0, 28.0));
}

final uiPreferencesProvider =
    NotifierProvider<UiPreferencesNotifier, UiPreferences>(
  UiPreferencesNotifier.new,
);

/// 自定义设计令牌（Design Tokens）
@immutable
class TavernThemeTokens extends ThemeExtension<TavernThemeTokens> {
  const TavernThemeTokens({
    required this.scaffoldBg,
    required this.surfaceGlass,
    required this.surfaceElevated,
    required this.glassBorder,
    required this.primaryText,
    required this.secondaryText,
    required this.narrationText,
    required this.dialogueAccent,
    required this.userBubbleBg,
    required this.aiBubbleBg,
    required this.accent,
    required this.usePortraitBackdrop,
    required this.isDark,
  });

  final Color scaffoldBg;
  final Color surfaceGlass;
  final Color surfaceElevated;
  final Color glassBorder;
  final Color primaryText;
  final Color secondaryText;
  final Color narrationText;
  final Color dialogueAccent;
  final Color userBubbleBg;
  final Color aiBubbleBg;
  final Color accent;
  final bool usePortraitBackdrop;
  final bool isDark;

  static const animeGlass = TavernThemeTokens(
    scaffoldBg: Color(0xFF0E101A),
    surfaceGlass: Color(0x7A161A2B),
    surfaceElevated: Color(0xB81C2136),
    glassBorder: Color(0x3DFFFFFF),
    primaryText: Color(0xFFF4F5FA),
    secondaryText: Color(0xFFB5BCD4),
    narrationText: Color(0xFFC3CAE0),
    dialogueAccent: Color(0xFFFFD8A8),
    userBubbleBg: Color(0xCC6B5CE7),
    aiBubbleBg: Color(0x8C171B2C),
    accent: Color(0xFF9D8CFF),
    usePortraitBackdrop: true,
    isDark: true,
  );

  static const midnight = TavernThemeTokens(
    scaffoldBg: Color(0xFF0B0D12),
    surfaceGlass: Color(0xE6141720),
    surfaceElevated: Color(0xFF1B1F2B),
    glassBorder: Color(0x1FFFFFFF),
    primaryText: Color(0xFFECEEF5),
    secondaryText: Color(0xFF8F96AB),
    narrationText: Color(0xFFA7AEC2),
    dialogueAccent: Color(0xFF9CC8FF),
    userBubbleBg: Color(0xFF3A4D8F),
    aiBubbleBg: Color(0xFF151923),
    accent: Color(0xFF7AA2F7),
    usePortraitBackdrop: false,
    isDark: true,
  );

  static const warmPaper = TavernThemeTokens(
    scaffoldBg: Color(0xFFF6F0E4),
    surfaceGlass: Color(0xDEFCF9F2),
    surfaceElevated: Color(0xFFFFFDF8),
    glassBorder: Color(0x1F5A4632),
    primaryText: Color(0xFF2D251E),
    secondaryText: Color(0xFF7B6D5D),
    narrationText: Color(0xFF5D5043),
    dialogueAccent: Color(0xFF9C4221),
    userBubbleBg: Color(0xFF7C5A43),
    aiBubbleBg: Color(0xFFFDFBF7),
    accent: Color(0xFFB55D3C),
    usePortraitBackdrop: false,
    isDark: false,
  );

  @override
  TavernThemeTokens copyWith({
    Color? scaffoldBg,
    Color? surfaceGlass,
    Color? surfaceElevated,
    Color? glassBorder,
    Color? primaryText,
    Color? secondaryText,
    Color? narrationText,
    Color? dialogueAccent,
    Color? userBubbleBg,
    Color? aiBubbleBg,
    Color? accent,
    bool? usePortraitBackdrop,
    bool? isDark,
  }) {
    return TavernThemeTokens(
      scaffoldBg: scaffoldBg ?? this.scaffoldBg,
      surfaceGlass: surfaceGlass ?? this.surfaceGlass,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      glassBorder: glassBorder ?? this.glassBorder,
      primaryText: primaryText ?? this.primaryText,
      secondaryText: secondaryText ?? this.secondaryText,
      narrationText: narrationText ?? this.narrationText,
      dialogueAccent: dialogueAccent ?? this.dialogueAccent,
      userBubbleBg: userBubbleBg ?? this.userBubbleBg,
      aiBubbleBg: aiBubbleBg ?? this.aiBubbleBg,
      accent: accent ?? this.accent,
      usePortraitBackdrop: usePortraitBackdrop ?? this.usePortraitBackdrop,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  TavernThemeTokens lerp(ThemeExtension<TavernThemeTokens>? other, double t) {
    if (other is! TavernThemeTokens) return this;
    return TavernThemeTokens(
      scaffoldBg: Color.lerp(scaffoldBg, other.scaffoldBg, t) ?? scaffoldBg,
      surfaceGlass:
          Color.lerp(surfaceGlass, other.surfaceGlass, t) ?? surfaceGlass,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t) ??
          surfaceElevated,
      glassBorder:
          Color.lerp(glassBorder, other.glassBorder, t) ?? glassBorder,
      primaryText:
          Color.lerp(primaryText, other.primaryText, t) ?? primaryText,
      secondaryText:
          Color.lerp(secondaryText, other.secondaryText, t) ?? secondaryText,
      narrationText:
          Color.lerp(narrationText, other.narrationText, t) ?? narrationText,
      dialogueAccent: Color.lerp(dialogueAccent, other.dialogueAccent, t) ??
          dialogueAccent,
      userBubbleBg:
          Color.lerp(userBubbleBg, other.userBubbleBg, t) ?? userBubbleBg,
      aiBubbleBg: Color.lerp(aiBubbleBg, other.aiBubbleBg, t) ?? aiBubbleBg,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      usePortraitBackdrop:
          t < 0.5 ? usePortraitBackdrop : other.usePortraitBackdrop,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

ThemeData buildTavernTheme(TavernThemePreset preset) {
  final tokens = switch (preset) {
    TavernThemePreset.animeGlass => TavernThemeTokens.animeGlass,
    TavernThemePreset.midnight => TavernThemeTokens.midnight,
    TavernThemePreset.warmPaper => TavernThemeTokens.warmPaper,
  };

  final brightness = tokens.isDark ? Brightness.dark : Brightness.light;
  final colorScheme = ColorScheme.fromSeed(
    seedColor: tokens.accent,
    brightness: brightness,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: tokens.scaffoldBg,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      foregroundColor: tokens.primaryText,
    ),
    extensions: <ThemeExtension<dynamic>>[tokens],
  );
}

extension TavernThemeContext on BuildContext {
  TavernThemeTokens get tavernTokens =>
      Theme.of(this).extension<TavernThemeTokens>() ??
      TavernThemeTokens.animeGlass;
}

/// 通用毛玻璃容器组件（核心氛围组件）
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.blur = 16.0,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.padding,
    this.color,
    this.borderColor,
  });

  final Widget child;
  final double blur;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: color ?? tokens.surfaceGlass,
            borderRadius: borderRadius,
            border: Border.all(
              color: borderColor ?? tokens.glassBorder,
              width: 0.9,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: child,
          ),
        ),
      ),
    );
  }
}
