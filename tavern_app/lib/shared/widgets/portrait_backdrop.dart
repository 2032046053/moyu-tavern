import 'package:flutter/material.dart';
import '../../core/theme/tavern_theme.dart';
import '../../features/characters/domain/character.dart';
import '../../features/characters/domain/portrait_media.dart';
import 'tavern_portrait_image.dart';
import 'theme_ambient_effects.dart';

/// 全屏角色立绘 / 用户自定义背景氛围底衬组件
/// - 支持静态图、循环动态 WebP / GIF、静音循环 MP4 与真 Live2D（.moc3）
/// - 若用户设置了自定义聊天背景：无论浅色还是暗黑主题均渲染该自定义背景，并叠加自适应可读性柔化遮罩
/// - 未设置自定义背景时：在「立绘毛玻璃」风格下展示角色立绘，在浅色/极简风格下展示纯净主题底色
class PortraitBackdrop extends StatelessWidget {
  const PortraitBackdrop({
    super.key,
    required this.character,
    required this.dimOpacity,
    required this.child,
    this.customBackgroundUrl,
    this.customBackgroundMeta,
    this.ambientEffect = ThemeAmbientEffectType.none,
    this.live2dController,
  });

  final CharacterCardModel character;
  final double dimOpacity;
  final String? customBackgroundUrl;
  final Map<String, dynamic>? customBackgroundMeta;
  final ThemeAmbientEffectType ambientEffect;
  final TavernLive2dController? live2dController;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanCustom = customBackgroundUrl?.trim();
    final hasCustomBg = cleanCustom != null && cleanCustom.isNotEmpty;

    if (!hasCustomBg && !tokens.usePortraitBackdrop) {
      return ColoredBox(
        color: tokens.scaffoldBg,
        child: child,
      );
    }

    final imageSource = hasCustomBg
        ? cleanCustom
        : (character.portraitAssetOrUrl ??
            TavernPortraitImage.seraphinaPortrait);
    final activeType = hasCustomBg
        ? PortraitMediaTypeExt.inferFromUrl(cleanCustom)
        : character.effectivePortraitType;
    final activeMeta = hasCustomBg
        ? (customBackgroundMeta != null && customBackgroundMeta!.isNotEmpty
            ? PortraitMediaMeta.fromJson(customBackgroundMeta)
            : PortraitMediaMeta(mediaUrl: cleanCustom))
        : character.portraitMeta;

    // 浅色主题下使用与主题底色融合的柔雾遮罩，暗黑主题下使用深色压暗渐变，确保对话文字清晰可读
    final overlayBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
    final topAlpha = tokens.isDark
        ? (dimOpacity + 0.10).clamp(0.0, 0.92)
        : (dimOpacity + 0.14).clamp(0.22, 0.90);
    final midAlpha = tokens.isDark
        ? (dimOpacity * 0.72).clamp(0.0, 0.85)
        : (dimOpacity * 0.82).clamp(0.18, 0.86);
    final lowAlpha = tokens.isDark
        ? (dimOpacity + 0.12).clamp(0.0, 0.92)
        : (dimOpacity + 0.16).clamp(0.24, 0.92);
    final bottomAlpha = tokens.isDark
        ? (dimOpacity + 0.28).clamp(0.0, 0.96)
        : (dimOpacity + 0.24).clamp(0.32, 0.95);

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 全屏背景层（支持静态图 / 动态 WebP / GIF / 循环 MP4 / Live2D，独立重绘边界与聊天流解耦）
        RepaintBoundary(
          child: TavernPortraitImage(
            source: imageSource,
            portraitType: activeType,
            portraitMeta: activeMeta,
            enableVideo: true,
            enableLive2d: true,
            interactive: activeMeta.interactive,
            maxDecodeWidth: 1280,
            live2dController: live2dController,
            alignment: hasCustomBg
                ? Alignment.center
                : const Alignment(0, -0.30),
            fallbackColors: character.themeColors,
          ),
        ),

        // 2. 柔化渐变可读性遮罩（可在设置与右侧抽屉实时调节浓度）
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.32, 0.72, 1.0],
                colors: [
                  overlayBase.withOpacityCompat(topAlpha),
                  overlayBase.withOpacityCompat(midAlpha),
                  overlayBase.withOpacityCompat(lowAlpha),
                  overlayBase.withOpacityCompat(bottomAlpha),
                ],
              ),
            ),
          ),
        ),

        // 3. 轻柔主题氛围粒子特效层（不遮挡阅读，提升沉浸精致感）
        if (ambientEffect != ThemeAmbientEffectType.none)
          ThemeAmbientOverlay(
            effectType: ambientEffect,
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            particleCount: 12,
            isDark: tokens.isDark,
          ),

        // 4. 页面前景内容
        child,
      ],
    );
  }
}
