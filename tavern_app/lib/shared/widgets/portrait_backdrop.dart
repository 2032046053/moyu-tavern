import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/theme/tavern_theme.dart';
import '../../features/characters/domain/character.dart';

/// 全屏角色立绘氛围底衬组件
/// - 在「立绘毛玻璃」风格下：展示全屏角色立绘（或高颜值氛围光晕占位）+ 柔暗渐变遮罩，保证文字清晰可读
/// - 在「深空暗夜 / 暖纸书卷」风格下：平滑切换为纯粹单色阅读底色
class PortraitBackdrop extends StatelessWidget {
  const PortraitBackdrop({
    super.key,
    required this.character,
    required this.dimOpacity,
    required this.child,
  });

  final CharacterCardModel character;
  final double dimOpacity;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    if (!tokens.usePortraitBackdrop) {
      return ColoredBox(
        color: tokens.scaffoldBg,
        child: child,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 底层角色立绘或二次元氛围光晕底图
        if (character.portraitAssetOrUrl != null &&
            character.portraitAssetOrUrl!.startsWith('http'))
          Image.network(
            character.portraitAssetOrUrl!,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.25), // 优先保留人物上半身与面部
            errorBuilder: (_, __, ___) => _AtmosphereArtCanvas(
              colors: character.themeColors,
              accent: character.accentColor,
              initial: character.name.characters.first,
            ),
          )
        else
          _AtmosphereArtCanvas(
            colors: character.themeColors,
            accent: character.accentColor,
            initial: character.name.characters.first,
          ),

        // 2. 上下柔化暗角 + 可调节阅读压暗遮罩（保护前景文字对比度）
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.35, 0.72, 1.0],
                colors: [
                  Colors.black.withOpacityCompat((dimOpacity + 0.14).clamp(0.0, 0.92)),
                  Colors.black.withOpacityCompat((dimOpacity * 0.78).clamp(0.0, 0.85)),
                  Colors.black.withOpacityCompat((dimOpacity + 0.12).clamp(0.0, 0.92)),
                  Colors.black.withOpacityCompat((dimOpacity + 0.28).clamp(0.0, 0.96)),
                ],
              ),
            ),
          ),
        ),

        // 3. 页面前景内容
        child,
      ],
    );
  }
}

/// 离线 Phase 0 专属：多层星尘光晕与柔光立绘氛围占位画布
class _AtmosphereArtCanvas extends StatelessWidget {
  const _AtmosphereArtCanvas({
    required this.colors,
    required this.accent,
    required this.initial,
  });

  final List<Color> colors;
  final Color accent;
  final String initial;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
          ),
        ),
        CustomPaint(
          painter: _BokehAuraPainter(accent: accent),
        ),
        // 居中淡雅艺术水印（接入真实角色立绘图片后会自动被立绘替代）
        Positioned(
          top: 90,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    accent.withOpacityCompat(0.24),
                    accent.withOpacityCompat(0.04),
                    Colors.transparent,
                  ],
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                initial,
                style: TextStyle(
                  fontSize: 112,
                  fontWeight: FontWeight.w200,
                  color: Colors.white.withOpacityCompat(0.14),
                  letterSpacing: 4,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BokehAuraPainter extends CustomPainter {
  const _BokehAuraPainter({required this.accent});

  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final rng = math.Random(42);

    // 顶部与左下柔光球
    final glowPaint1 = Paint()
      ..shader = RadialGradient(
        colors: [
          accent.withOpacityCompat(0.32),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(size.width * 0.82, size.height * 0.18),
          radius: size.width * 0.65,
        ),
      );
    canvas.drawRect(Offset.zero & size, glowPaint1);

    final glowPaint2 = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.white.withOpacityCompat(0.09),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(size.width * 0.15, size.height * 0.62),
          radius: size.width * 0.55,
        ),
      );
    canvas.drawRect(Offset.zero & size, glowPaint2);

    // 细腻浮光微粒
    for (var i = 0; i < 24; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height * 0.85;
      final radius = 1.2 + rng.nextDouble() * 3.2;
      final opacity = 0.08 + rng.nextDouble() * 0.22;
      final particlePaint = Paint()
        ..color = (i.isEven ? Colors.white : accent).withOpacityCompat(opacity);
      canvas.drawCircle(Offset(dx, dy), radius, particlePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _BokehAuraPainter oldDelegate) =>
      oldDelegate.accent != accent;
}
