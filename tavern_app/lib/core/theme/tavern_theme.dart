import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 阅读排版模式
enum ReadingMode {
  immersive, // 沉浸小说模式（全宽排版、对话高亮）
  bubble, // 现代气泡模式（头像 + 气泡）
}

/// 头像挂件样式枚举（对标 B站个性装扮头像框）
enum AvatarFrameStyle {
  sakuraMusic, // 音律樱粉双环星徽框
  sweetRibbon, // 甜莓女仆粉金丝带框
  snowKitsune, // 霜雪狐娘冰紫雪花框
  peachBlossom, // 蜜桃精灵暖桃繁花框
  immortalJade, // 青莲谪仙天青玉莲框
  starlightGold, // 星渊金紫星轨框
  azureHalo, // 碧蓝夏空光环框
  cyberNeon, // 赛博电音霓虹框
  crimsonSeal, // 绯月古卷朱印框
  minimalist, // 极简无挂件
}

/// 全方位二次元特化主题与阅读风格枚举
enum TavernThemePreset {
  bilibiliSakura, // 音律炫彩 · 樱粉潮流（B站装扮风明亮特化）
  sweetMaid, // 甜莓女仆 · 草莓咖啡（软萌粉白二次元特化）
  snowFox, // 霜雪狐娘 · 幻紫绒耳（雪境灵狐紫白特化）
  peachSprite, // 蜜桃精灵 · 盛夏软萌（暖桃温室清新特化）
  immortalSage, // 青莲谪仙 · 水墨清霜（古风谪仙男子天青玉白特化）
  animeGlass, // 星穹幻想 · 立绘毛玻璃（深邃二次元立绘风）
  azureArchive, // 碧蓝夏空 · 清新海盐（清爽蓝白二次元特化）
  cyberNeon, // 霓虹电音 · 赛博夜城（暗黑霓虹二次元特化）
  crimsonScroll, // 绯月古卷 · 浮世茶烟（国风二次元暖白特化）
  midnight, // 深空暗夜（纯享极简暗黑）
}

extension TavernThemePresetMeta on TavernThemePreset {
  String get label => switch (this) {
        TavernThemePreset.bilibiliSakura => '音律樱粉',
        TavernThemePreset.sweetMaid => '甜莓女仆',
        TavernThemePreset.snowFox => '霜雪狐娘',
        TavernThemePreset.peachSprite => '蜜桃精灵',
        TavernThemePreset.immortalSage => '青莲谪仙',
        TavernThemePreset.animeGlass => '星穹毛玻璃',
        TavernThemePreset.azureArchive => '碧蓝夏空',
        TavernThemePreset.cyberNeon => '赛博电音',
        TavernThemePreset.crimsonScroll => '绯月古卷',
        TavernThemePreset.midnight => '极简暗夜',
      };

  String get fullTitle => switch (this) {
        TavernThemePreset.bilibiliSakura => '音律炫彩 · 樱粉潮流装扮',
        TavernThemePreset.sweetMaid => '甜莓女仆 · 草莓执事装扮',
        TavernThemePreset.snowFox => '霜雪狐娘 · 幻紫雪境装扮',
        TavernThemePreset.peachSprite => '蜜桃精灵 · 盛夏软萌装扮',
        TavernThemePreset.immortalSage => '青莲谪仙 · 水墨清霜装扮',
        TavernThemePreset.animeGlass => '星穹幻想 · 立绘毛玻璃装扮',
        TavernThemePreset.azureArchive => '碧蓝夏空 · 清新海盐装扮',
        TavernThemePreset.cyberNeon => '霓虹电音 · 赛博夜城装扮',
        TavernThemePreset.crimsonScroll => '绯月古卷 · 浮世茶烟装扮',
        TavernThemePreset.midnight => '深空暗夜 · 纯享极简阅读',
      };

  String get subtitle => switch (this) {
        TavernThemePreset.bilibiliSakura =>
          'B站同款元气樱粉配色 · 专属头图横幅 · 音律头像挂件',
        TavernThemePreset.sweetMaid =>
          '元气双马尾甜莓女仆立绘 · 草莓奶油粉底 · 爱心丝带头像框',
        TavernThemePreset.snowFox =>
          '银发软萌狐耳娘雪境立绘 · 梦幻冰紫浅底 · 霜雪灵狐挂件',
        TavernThemePreset.peachSprite =>
          '日光温室软萌蜜桃妹子 · 暖桃元气渐变 · 盛夏繁花挂件',
        TavernThemePreset.immortalSage =>
          '古风谪仙男子云海雅韵 · 天青玉白水墨底 · 青莲玉佩头像框',
        TavernThemePreset.animeGlass =>
          '全屏星渊立绘底衬 · 半透明深紫毛玻璃 · 星轨头像框',
        TavernThemePreset.azureArchive =>
          '清爽天青浅蓝底 · 学园蔚蓝几何背景特化 · 光环头像框',
        TavernThemePreset.cyberNeon =>
          '雨夜霓虹背景特化 · 电光青粉双色描边 · 赛博铭牌',
        TavernThemePreset.crimsonScroll =>
          '宣纸暖玉特化底纹 · 夜雪纸伞意境头图 · 朱印挂件',
        TavernThemePreset.midnight => '无背景插画干扰 · 纯粹护眼暗黑模式',
      };

  /// 对标 B站装扮编号铭牌
  String get serialCode => switch (this) {
        TavernThemePreset.bilibiliSakura => 'CD.019001',
        TavernThemePreset.sweetMaid => 'SM.052013',
        TavernThemePreset.snowFox => 'SF.090818',
        TavernThemePreset.peachSprite => 'PS.061507',
        TavernThemePreset.immortalSage => 'ZX.000099',
        TavernThemePreset.animeGlass => 'ST.000721',
        TavernThemePreset.azureArchive => 'BA.020415',
        TavernThemePreset.cyberNeon => 'CB.077209',
        TavernThemePreset.crimsonScroll => 'FY.008812',
        TavernThemePreset.midnight => 'MN.000001',
      };

  String get badgeSeriesName => switch (this) {
        TavernThemePreset.bilibiliSakura => '音律联觉限定',
        TavernThemePreset.sweetMaid => '甜莓女仆限定',
        TavernThemePreset.snowFox => '雪境灵狐典藏',
        TavernThemePreset.peachSprite => '盛夏蜜桃特辑',
        TavernThemePreset.immortalSage => '青莲谪仙雅集',
        TavernThemePreset.animeGlass => '星渊观测典藏',
        TavernThemePreset.azureArchive => '夏空学园纪念',
        TavernThemePreset.cyberNeon => '霓虹夜城特辑',
        TavernThemePreset.crimsonScroll => '浮世茶烟绘卷',
        TavernThemePreset.midnight => '静谧阅读基础',
      };

  String get bannerAsset => switch (this) {
        TavernThemePreset.bilibiliSakura => 'assets/portraits/sakura_banner.jpg',
        TavernThemePreset.sweetMaid => 'assets/portraits/sweet_maid.jpg',
        TavernThemePreset.snowFox => 'assets/portraits/snow_fox.jpg',
        TavernThemePreset.peachSprite => 'assets/portraits/peach_sprite.jpg',
        TavernThemePreset.immortalSage => 'assets/portraits/immortal_sage.jpg',
        TavernThemePreset.animeGlass => 'assets/portraits/seraphina.jpg',
        TavernThemePreset.azureArchive => 'assets/portraits/azure_banner.jpg',
        TavernThemePreset.cyberNeon => 'assets/portraits/kuroha.jpg',
        TavernThemePreset.crimsonScroll => 'assets/portraits/linwan.jpg',
        TavernThemePreset.midnight => 'assets/portraits/seraphina.jpg',
      };

  AvatarFrameStyle get frameStyle => switch (this) {
        TavernThemePreset.bilibiliSakura => AvatarFrameStyle.sakuraMusic,
        TavernThemePreset.sweetMaid => AvatarFrameStyle.sweetRibbon,
        TavernThemePreset.snowFox => AvatarFrameStyle.snowKitsune,
        TavernThemePreset.peachSprite => AvatarFrameStyle.peachBlossom,
        TavernThemePreset.immortalSage => AvatarFrameStyle.immortalJade,
        TavernThemePreset.animeGlass => AvatarFrameStyle.starlightGold,
        TavernThemePreset.azureArchive => AvatarFrameStyle.azureHalo,
        TavernThemePreset.cyberNeon => AvatarFrameStyle.cyberNeon,
        TavernThemePreset.crimsonScroll => AvatarFrameStyle.crimsonSeal,
        TavernThemePreset.midnight => AvatarFrameStyle.minimalist,
      };
}

/// 颜色透明度兼容扩展
extension ColorAlphaCompat on Color {
  Color withOpacityCompat(double opacity) {
    final clamped = opacity.clamp(0.0, 1.0);
    return withAlpha((clamped * 255).round());
  }
}

/// 全局外观与操控偏好状态（默认启用 B站风「音律樱粉」或可随时切换全部 6 套主题）
@immutable
class UiPreferences {
  const UiPreferences({
    this.preset = TavernThemePreset.bilibiliSakura,
    this.readingMode = ReadingMode.immersive,
    this.fontSize = 15.5,
    this.lineHeight = 1.68,
    this.backdropDim = 0.48,
    this.glassBlur = 15.0,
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

/// 全方位二次元特化设计令牌（Design Tokens）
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
    required this.secondaryAccent,
    required this.homePatternColors,
    required this.usePortraitBackdrop,
    required this.hasHomeHeroBanner,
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
  final Color secondaryAccent;
  final List<Color> homePatternColors;
  final bool usePortraitBackdrop;
  final bool hasHomeHeroBanner;
  final bool isDark;

  /// 1. B站装扮同款：音律炫彩 · 樱粉潮流（饱满元气樱粉底色 + 顶部插画横幅 + 樱粉按钮）
  static const bilibiliSakura = TavernThemeTokens(
    scaffoldBg: Color(0xFFFFE5F0),
    surfaceGlass: Color(0xE0FFEBF3),
    surfaceElevated: Color(0xFFFFDCEB),
    glassBorder: Color(0x52FB7299),
    primaryText: Color(0xFF281822),
    secondaryText: Color(0xFF7B596C),
    narrationText: Color(0xFF5D4353),
    dialogueAccent: Color(0xFFD6336C),
    userBubbleBg: Color(0xFFFB7299),
    aiBubbleBg: Color(0xF0FFF1F7),
    accent: Color(0xFFFB7299),
    secondaryAccent: Color(0xFFFF9DB8),
    homePatternColors: [Color(0xFFFFCCE0), Color(0xFFFFE6F0), Color(0xFFF6E2FF)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1b. 甜莓女仆 · 草莓执事（软萌草莓奶昔粉）
  static const sweetMaid = TavernThemeTokens(
    scaffoldBg: Color(0xFFFFE3EB),
    surfaceGlass: Color(0xE0FFEBF1),
    surfaceElevated: Color(0xFFFFD8E4),
    glassBorder: Color(0x52F45B84),
    primaryText: Color(0xFF2B1720),
    secondaryText: Color(0xFF7D5566),
    narrationText: Color(0xFF5E3F4D),
    dialogueAccent: Color(0xFFD93664),
    userBubbleBg: Color(0xFFF45B84),
    aiBubbleBg: Color(0xF2FFF0F5),
    accent: Color(0xFFF45B84),
    secondaryAccent: Color(0xFFFFB5C8),
    homePatternColors: [Color(0xFFFFC8D9), Color(0xFFFFE5EE), Color(0xFFFFF0E5)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1c. 霜雪狐娘 · 幻紫雪境（冰紫绒雪柔和底色）
  static const snowFox = TavernThemeTokens(
    scaffoldBg: Color(0xFFEBE5FF),
    surfaceGlass: Color(0xE0F0ECFF),
    surfaceElevated: Color(0xFFE3DCFF),
    glassBorder: Color(0x4D8B6DFF),
    primaryText: Color(0xFF1F1A36),
    secondaryText: Color(0xFF5E5682),
    narrationText: Color(0xFF47406B),
    dialogueAccent: Color(0xFF6D4AFF),
    userBubbleBg: Color(0xFF8B6DFF),
    aiBubbleBg: Color(0xF2F3F0FF),
    accent: Color(0xFF8B6DFF),
    secondaryAccent: Color(0xFF7DD3FC),
    homePatternColors: [Color(0xFFD9CEFF), Color(0xFFEBE5FF), Color(0xFFE0F2FE)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1d. 蜜桃精灵 · 盛夏软萌（暖桃奶油清爽底色）
  static const peachSprite = TavernThemeTokens(
    scaffoldBg: Color(0xFFFFE8DC),
    surfaceGlass: Color(0xE0FFF0E8),
    surfaceElevated: Color(0xFFFFDFCE),
    glassBorder: Color(0x4DFF7B54),
    primaryText: Color(0xFF2D1E18),
    secondaryText: Color(0xFF805D4F),
    narrationText: Color(0xFF614539),
    dialogueAccent: Color(0xFFE0522D),
    userBubbleBg: Color(0xFFFF7B54),
    aiBubbleBg: Color(0xF2FFF3EC),
    accent: Color(0xFFFF7B54),
    secondaryAccent: Color(0xFFFFB26B),
    homePatternColors: [Color(0xFFFFD3BD), Color(0xFFFFE9DD), Color(0xFFFFF4D9)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1e. 青莲谪仙 · 水墨清霜（古风谪仙男子天青玉白特化）
  static const immortalSage = TavernThemeTokens(
    scaffoldBg: Color(0xFFDFEFEF),
    surfaceGlass: Color(0xE2E9F5F4),
    surfaceElevated: Color(0xFFD5EAE8),
    glassBorder: Color(0x4D1E968A),
    primaryText: Color(0xFF142828),
    secondaryText: Color(0xFF496B69),
    narrationText: Color(0xFF335250),
    dialogueAccent: Color(0xFF0F766E),
    userBubbleBg: Color(0xFF1E968A),
    aiBubbleBg: Color(0xF2ECF7F6),
    accent: Color(0xFF1E968A),
    secondaryAccent: Color(0xFF67C8BE),
    homePatternColors: [Color(0xFFC4E4E2), Color(0xFFDFEFEF), Color(0xFFE9F2F5)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 2. 星穹幻想 · 立绘毛玻璃（深邃星夜紫）
  static const animeGlass = TavernThemeTokens(
    scaffoldBg: Color(0xFF0E101A),
    surfaceGlass: Color(0x7A161A2B),
    surfaceElevated: Color(0xEB1C2136),
    glassBorder: Color(0x3DFFFFFF),
    primaryText: Color(0xFFF4F5FA),
    secondaryText: Color(0xFFB5BCD4),
    narrationText: Color(0xFFC3CAE0),
    dialogueAccent: Color(0xFFFFD8A8),
    userBubbleBg: Color(0xCC7C69EF),
    aiBubbleBg: Color(0x96171B2C),
    accent: Color(0xFF9D8CFF),
    secondaryAccent: Color(0xFFFBBF24),
    homePatternColors: [Color(0xFF1F163D), Color(0xFF121526), Color(0xFF0E101A)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 3. 碧蓝夏空 · 清新海盐（饱满蔚蓝学园清爽浅蓝二次元风）
  static const azureArchive = TavernThemeTokens(
    scaffoldBg: Color(0xFFDEEEFF),
    surfaceGlass: Color(0xE0E8F4FF),
    surfaceElevated: Color(0xFFD4EAFF),
    glassBorder: Color(0x4A2EA8FF),
    primaryText: Color(0xFF16273A),
    secondaryText: Color(0xFF4F6B88),
    narrationText: Color(0xFF3E5873),
    dialogueAccent: Color(0xFF0B72CC),
    userBubbleBg: Color(0xFF2EA8FF),
    aiBubbleBg: Color(0xF2EEF7FF),
    accent: Color(0xFF2EA8FF),
    secondaryAccent: Color(0xFF67E8F9),
    homePatternColors: [Color(0xFFC2E2FF), Color(0xFFDFEEFF), Color(0xFFD6F1FF)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 4. 霓虹电音 · 赛博夜城（高对比青粉电音暗黑二次元风）
  static const cyberNeon = TavernThemeTokens(
    scaffoldBg: Color(0xFF090D16),
    surfaceGlass: Color(0x94111827),
    surfaceElevated: Color(0xF0131B2E),
    glassBorder: Color(0x5200F0FF),
    primaryText: Color(0xFFF0F9FF),
    secondaryText: Color(0xFF94A3B8),
    narrationText: Color(0xFFCBD5E1),
    dialogueAccent: Color(0xFF22D3EE),
    userBubbleBg: Color(0xFFE11D74),
    aiBubbleBg: Color(0x9E0F172A),
    accent: Color(0xFFFF2E93),
    secondaryAccent: Color(0xFF00F0FF),
    homePatternColors: [Color(0xFF1E1035), Color(0xFF0B192C), Color(0xFF090D16)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 5. 绯月古卷 · 浮世茶烟（国风二次元暖宣纸朱砂特化）
  static const crimsonScroll = TavernThemeTokens(
    scaffoldBg: Color(0xFFF7ECE4),
    surfaceGlass: Color(0xE0FAF2EA),
    surfaceElevated: Color(0xFFF5E8DE),
    glassBorder: Color(0x3AC94A4A),
    primaryText: Color(0xFF2C221E),
    secondaryText: Color(0xFF7D6B61),
    narrationText: Color(0xFF5C4B42),
    dialogueAccent: Color(0xFFB83232),
    userBubbleBg: Color(0xFFC94A4A),
    aiBubbleBg: Color(0xF0FBF3EC),
    accent: Color(0xFFD94E4E),
    secondaryAccent: Color(0xFFEAB308),
    homePatternColors: [Color(0xFFF3DDD4), Color(0xFFF7ECE4), Color(0xFFF0E4D8)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 6. 极简深空暗夜（无背景画，纯享护眼）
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
    secondaryAccent: Color(0xFF9ECE6A),
    homePatternColors: [Color(0xFF0B0D12), Color(0xFF0B0D12), Color(0xFF0B0D12)],
    usePortraitBackdrop: false,
    hasHomeHeroBanner: false,
    isDark: true,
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
    Color? secondaryAccent,
    List<Color>? homePatternColors,
    bool? usePortraitBackdrop,
    bool? hasHomeHeroBanner,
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
      secondaryAccent: secondaryAccent ?? this.secondaryAccent,
      homePatternColors: homePatternColors ?? this.homePatternColors,
      usePortraitBackdrop: usePortraitBackdrop ?? this.usePortraitBackdrop,
      hasHomeHeroBanner: hasHomeHeroBanner ?? this.hasHomeHeroBanner,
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
      surfaceElevated:
          Color.lerp(surfaceElevated, other.surfaceElevated, t) ??
              surfaceElevated,
      glassBorder:
          Color.lerp(glassBorder, other.glassBorder, t) ?? glassBorder,
      primaryText:
          Color.lerp(primaryText, other.primaryText, t) ?? primaryText,
      secondaryText:
          Color.lerp(secondaryText, other.secondaryText, t) ?? secondaryText,
      narrationText:
          Color.lerp(narrationText, other.narrationText, t) ?? narrationText,
      dialogueAccent:
          Color.lerp(dialogueAccent, other.dialogueAccent, t) ?? dialogueAccent,
      userBubbleBg:
          Color.lerp(userBubbleBg, other.userBubbleBg, t) ?? userBubbleBg,
      aiBubbleBg: Color.lerp(aiBubbleBg, other.aiBubbleBg, t) ?? aiBubbleBg,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      secondaryAccent:
          Color.lerp(secondaryAccent, other.secondaryAccent, t) ??
              secondaryAccent,
      homePatternColors:
          t < 0.5 ? homePatternColors : other.homePatternColors,
      usePortraitBackdrop:
          t < 0.5 ? usePortraitBackdrop : other.usePortraitBackdrop,
      hasHomeHeroBanner: t < 0.5 ? hasHomeHeroBanner : other.hasHomeHeroBanner,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

TavernThemeTokens tokensForPreset(TavernThemePreset preset) {
  return switch (preset) {
    TavernThemePreset.bilibiliSakura => TavernThemeTokens.bilibiliSakura,
    TavernThemePreset.sweetMaid => TavernThemeTokens.sweetMaid,
    TavernThemePreset.snowFox => TavernThemeTokens.snowFox,
    TavernThemePreset.peachSprite => TavernThemeTokens.peachSprite,
    TavernThemePreset.immortalSage => TavernThemeTokens.immortalSage,
    TavernThemePreset.animeGlass => TavernThemeTokens.animeGlass,
    TavernThemePreset.azureArchive => TavernThemeTokens.azureArchive,
    TavernThemePreset.cyberNeon => TavernThemeTokens.cyberNeon,
    TavernThemePreset.crimsonScroll => TavernThemeTokens.crimsonScroll,
    TavernThemePreset.midnight => TavernThemeTokens.midnight,
  };
}

ThemeData buildTavernTheme(TavernThemePreset preset) {
  final tokens = tokensForPreset(preset);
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
      TavernThemeTokens.bilibiliSakura;
}

/// 通用毛玻璃容器组件（内置透明 Material 画布确保水波纹清晰呈现）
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
              width: 0.95,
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

/// B站装扮同款：粉丝专属装扮编号铭牌组件（如 CD.019001）
class GarbSerialBadge extends StatelessWidget {
  const GarbSerialBadge({
    super.key,
    required this.preset,
    this.compact = false,
  });

  final TavernThemePreset preset;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = tokensForPreset(preset);
    final startColor = Color.lerp(tokens.accent, Colors.black, 0.14)!;
    final endColor = Color.lerp(
      Color.lerp(tokens.accent, tokens.secondaryAccent, 0.35)!,
      Colors.black,
      0.24,
    )!;
    const textShadow = [
      Shadow(
        blurRadius: 4,
        color: Color(0x88000000),
        offset: Offset(0, 1),
      ),
    ];
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 9 : 10,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            startColor.withOpacityCompat(0.95),
            endColor.withOpacityCompat(0.94),
          ],
        ),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: Colors.white.withOpacityCompat(0.45),
          width: 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.20),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.auto_awesome_rounded,
            size: 11,
            color: Colors.white,
          ),
          const SizedBox(width: 4),
          if (!compact) ...[
            Text(
              preset.badgeSeriesName,
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: Colors.white,
                shadows: textShadow,
              ),
            ),
            Container(
              width: 1,
              height: 9,
              margin: const EdgeInsets.symmetric(horizontal: 5),
              color: Colors.white60,
            ),
          ],
          Text(
            preset.serialCode,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: 0.5,
              shadows: textShadow,
            ),
          ),
        ],
      ),
    );
  }
}
