import 'package:flutter/material.dart';
import '../../core/layout/tavern_responsive.dart';
import '../../core/theme/tavern_theme.dart';
import '../../features/characters/domain/character.dart';
import '../../features/characters/domain/portrait_media.dart';
import 'tavern_portrait_image.dart';
import 'theme_ambient_effects.dart';

/// 全屏角色立绘 / 用户自定义背景氛围底衬组件
/// - 支持静态高清立绘（自带 2.5D 微呼吸律动）、循环动态 WebP / GIF、静音循环 MP4 与真 Live2D（.moc3）
/// - 按屏幕像素密度自适应解码上限（1280~1920），兼顾高分屏发丝级清晰度与低显存占用
/// - 叠加柔和电影级氛围轮廓光 + 可调可读性渐变遮罩 + 8 系主题动态特效层
class PortraitBackdrop extends StatelessWidget {
  const PortraitBackdrop({
    super.key,
    required this.character,
    required this.dimOpacity,
    required this.child,
    this.customBackgroundUrl,
    this.customBackgroundMeta,
    this.ambientEffect = ThemeAmbientEffectType.none,
    this.effectLevel = AmbientEffectLevel.standard,
    this.enableBreathing = true,
    this.live2dController,
  });

  final CharacterCardModel character;
  final double dimOpacity;
  final String? customBackgroundUrl;
  final Map<String, dynamic>? customBackgroundMeta;
  final ThemeAmbientEffectType ambientEffect;
  final AmbientEffectLevel effectLevel;
  final bool enableBreathing;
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
        ? (inferPairedPortraitMediaUrl(cleanCustom) ?? cleanCustom)
        : (character.verticalPortraitSource ??
            TavernPortraitImage.seraphinaPortrait);
    final activeType = hasCustomBg
        ? PortraitMediaTypeExt.inferFromUrl(imageSource)
        : character.effectivePortraitType;
    final activeMeta = hasCustomBg
        ? (customBackgroundMeta != null && customBackgroundMeta!.isNotEmpty
            ? PortraitMediaMeta.fromJson(customBackgroundMeta)
            : PortraitMediaMeta(mediaUrl: imageSource))
        : character.verticalPortraitMeta;

    // 按当前设备与平台动态决定高清解码宽度：手机网页端收敛至 768~960px 防 OOM，桌面与原生 App 保持 1280~2560px 真 2K
    final targetDecodeW = recommendedBackdropDecodeWidth(context);
    final allowStageVideo =
        isSafeForInlineWebVideo(context, isPrimaryStage: true);
    final resolvedType = activeType != PortraitMediaType.image
        ? activeType
        : PortraitMediaTypeExt.inferFromUrl(imageSource);
    final actuallyPlayingDynamic = switch (resolvedType) {
      PortraitMediaType.image => false,
      PortraitMediaType.animatedImage => true,
      PortraitMediaType.video => allowStageVideo,
      PortraitMediaType.live2d => allowStageVideo,
    };

    // 对静态图以及在微信浏览器中安全降级为高清封面的视频背景施加 2.5D 微呼吸律动，始终保有灵动生机
    final shouldBreathe = enableBreathing && !actuallyPlayingDynamic;

    // 浅色主题下使用与主题底色融合的柔雾遮罩，暗黑主题下使用深色压暗渐变；
    // 当用户将遮罩调至 0%（<= 0.01）时彻底零遮罩，完整清晰直看背后高清立绘！
    final pureClear = dimOpacity <= 0.01;
    final overlayBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
    final topAlpha = pureClear
        ? 0.0
        : (dimOpacity * (tokens.isDark ? 0.92 : 0.96)).clamp(0.0, 0.88);
    final midAlpha = pureClear
        ? 0.0
        : (dimOpacity * (tokens.isDark ? 0.58 : 0.66)).clamp(0.0, 0.80);
    final lowAlpha = pureClear
        ? 0.0
        : (dimOpacity * (tokens.isDark ? 0.96 : 1.02)).clamp(0.0, 0.90);
    final bottomAlpha = pureClear
        ? 0.0
        : (dimOpacity * (tokens.isDark ? 1.18 : 1.12)).clamp(0.0, 0.94);

    Widget portraitLayer = TavernPortraitImage(
      source: imageSource,
      portraitType: activeType,
      portraitMeta: activeMeta,
      enableVideo: allowStageVideo,
      enableLive2d: allowStageVideo,
      interactive: activeMeta.interactive,
      maxDecodeWidth: targetDecodeW,
      live2dController: live2dController,
      alignment: hasCustomBg
          ? Alignment.center
          : const Alignment(0, -0.32),
      fallbackColors: character.themeColors,
    );

    if (shouldBreathe) {
      portraitLayer = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.032,
        maxOffsetY: 3.6,
        child: portraitLayer,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 全屏高清背景 / 立绘层（独立重绘边界与聊天流解耦）
        RepaintBoundary(child: portraitLayer),

        // 2. 柔化渐变可读性遮罩（dimOpacity == 0 时完全跳过，原画立绘 0 遮挡清晰展现）
        if (!pureClear)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.30, 0.70, 1.0],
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

        // 3. 电影级角色色轻柔氛围轮廓光（纯透明模式下跳过暗角，保留原画通透度）
        if (!pureClear && effectLevel != AmbientEffectLevel.minimal)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.0, -0.58),
                  radius: 1.15,
                  stops: const [0.0, 0.55, 1.0],
                  colors: [
                    character.accentColor
                        .withOpacityCompat(tokens.isDark ? 0.11 : 0.07),
                    Colors.transparent,
                    (tokens.isDark ? Colors.black : tokens.scaffoldBg)
                        .withOpacityCompat(tokens.isDark ? 0.24 : 0.14),
                  ],
                ),
              ),
            ),
          ),

        // 4. 8 系主题动态氛围粒子特效层（受用户特效档位控制，不遮挡阅读）
        if (ambientEffect != ThemeAmbientEffectType.none &&
            effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: ambientEffect,
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            particleCount: 15,
            isDark: tokens.isDark,
            level: effectLevel,
          ),

        // 5. 页面前景内容
        child,
      ],
    );
  }
}
