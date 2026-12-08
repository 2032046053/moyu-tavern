import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/theme/tavern_theme.dart';

/// 主题动态氛围特效类型
enum ThemeAmbientEffectType {
  petals, // 樱花 / 玫瑰花瓣飘落旋转
  stardust, // 鎏金星尘升腾与十字星芒闪烁
  snowfall, // 霜雪 / 羽翼 / 夜雨光点优雅飘洒
  cyberGlow, // 霓虹流光气泡与柔光光斑漂浮
  none, // 极简无特效
}

/// 轻量化高定主题动态氛围特效层（纯 CustomPainter，全 IgnorePointer，60fps 流畅低耗）
class ThemeAmbientOverlay extends StatefulWidget {
  const ThemeAmbientOverlay({
    super.key,
    required this.effectType,
    required this.primaryColor,
    required this.secondaryColor,
    this.particleCount = 18,
    this.isDark = false,
  });

  final ThemeAmbientEffectType effectType;
  final Color primaryColor;
  final Color secondaryColor;
  final int particleCount;
  final bool isDark;

  @override
  State<ThemeAmbientOverlay> createState() => _ThemeAmbientOverlayState();
}

class _ThemeAmbientOverlayState extends State<ThemeAmbientOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
      value: 0.25,
    );
    if (widget.effectType != ThemeAmbientEffectType.none && !_isWidgetTest) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant ThemeAmbientOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.effectType == ThemeAmbientEffectType.none || _isWidgetTest) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.effectType == ThemeAmbientEffectType.none) {
      return const SizedBox.shrink();
    }
    return RepaintBoundary(
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            return CustomPaint(
              isComplex: true,
              willChange: true,
              painter: _AmbientParticlePainter(
                progress: _controller.value,
                effectType: widget.effectType,
                primaryColor: widget.primaryColor,
                secondaryColor: widget.secondaryColor,
                particleCount: widget.particleCount,
                isDark: widget.isDark,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _AmbientParticlePainter extends CustomPainter {
  const _AmbientParticlePainter({
    required this.progress,
    required this.effectType,
    required this.primaryColor,
    required this.secondaryColor,
    required this.particleCount,
    required this.isDark,
  });

  final double progress;
  final ThemeAmbientEffectType effectType;
  final Color primaryColor;
  final Color secondaryColor;
  final int particleCount;
  final bool isDark;

  double _seeded(int idx, int salt) {
    final x = math.sin((idx + 1) * 12.9898 + salt * 78.233) * 43758.5453;
    return x - x.floorToDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()..isAntiAlias = true;

    for (var i = 0; i < particleCount; i++) {
      final seedX = _seeded(i, 1);
      final seedY = _seeded(i, 2);
      final speed = 0.55 + _seeded(i, 3) * 0.9;
      final sizeFactor = 0.55 + _seeded(i, 4) * 0.95;
      final phase = _seeded(i, 5) * math.pi * 2;
      final useSecondary = i % 3 == 0;
      final baseColor = useSecondary ? secondaryColor : primaryColor;

      switch (effectType) {
        case ThemeAmbientEffectType.petals:
          final yNorm = (seedY + progress * speed) % 1.15 - 0.08;
          final sway =
              math.sin(progress * math.pi * 4 + phase) * (16 * sizeFactor);
          final x = (seedX * size.width + sway) % (size.width + 24) - 12;
          final y = yNorm * size.height;
          final rot = progress * math.pi * 3 * (i.isEven ? 1 : -1) + phase;
          final alpha = (isDark ? 0.55 : 0.42) *
              (0.65 + 0.35 * math.sin(progress * math.pi * 2 + phase));

          canvas.save();
          canvas.translate(x, y);
          canvas.rotate(rot);
          paint.color = baseColor.withOpacityCompat(alpha);
          final w = 7.5 * sizeFactor;
          final h = 4.2 * sizeFactor;
          canvas.drawOval(
            Rect.fromCenter(center: Offset.zero, width: w, height: h),
            paint,
          );
          canvas.restore();
          break;

        case ThemeAmbientEffectType.stardust:
          final yNorm = 1.08 - ((seedY + progress * speed * 0.75) % 1.16);
          final drift =
              math.cos(progress * math.pi * 2 + phase) * (10 * sizeFactor);
          final x = seedX * size.width + drift;
          final y = yNorm * size.height;
          final twinkle =
              0.35 + 0.65 * (0.5 + 0.5 * math.sin(progress * math.pi * 8 + phase));
          final alpha = (isDark ? 0.78 : 0.56) * twinkle;
          final r = (1.6 + 2.1 * sizeFactor) * (0.8 + 0.25 * twinkle);

          paint.color = baseColor.withOpacityCompat(alpha);
          canvas.drawCircle(Offset(x, y), r, paint);

          // 每 3 颗绘制一颗精致十字星芒
          if (i % 3 == 0) {
            final arm = r * 2.7;
            paint
              ..color = baseColor.withOpacityCompat(alpha * 0.75)
              ..strokeWidth = 0.9
              ..strokeCap = StrokeCap.round;
            canvas.drawLine(Offset(x - arm, y), Offset(x + arm, y), paint);
            canvas.drawLine(Offset(x, y - arm), Offset(x, y + arm), paint);
          }
          break;

        case ThemeAmbientEffectType.snowfall:
          final yNorm = (seedY + progress * speed * 0.85) % 1.12 - 0.06;
          final sway =
              math.sin(progress * math.pi * 3 + phase) * (12 * sizeFactor);
          final x = seedX * size.width + sway;
          final y = yNorm * size.height;
          final alpha = (isDark ? 0.55 : 0.44) * (0.6 + 0.4 * _seeded(i, 6));
          final r = 1.4 + 2.2 * sizeFactor;

          paint.color =
              (isDark ? Colors.white : baseColor).withOpacityCompat(alpha);
          canvas.drawCircle(Offset(x, y), r, paint);
          break;

        case ThemeAmbientEffectType.cyberGlow:
          final yNorm = 1.1 - ((seedY + progress * speed * 0.65) % 1.2);
          final x = seedX * size.width +
              math.sin(progress * math.pi * 2 + phase) * 14;
          final y = yNorm * size.height;
          final pulse = 0.55 + 0.45 * math.sin(progress * math.pi * 6 + phase);
          final r = 4.5 + 8.0 * sizeFactor;

          paint.color =
              baseColor.withOpacityCompat((isDark ? 0.22 : 0.16) * pulse);
          canvas.drawCircle(Offset(x, y), r, paint);

          paint.color =
              baseColor.withOpacityCompat((isDark ? 0.65 : 0.45) * pulse);
          canvas.drawCircle(Offset(x, y), r * 0.28, paint);
          break;

        case ThemeAmbientEffectType.none:
          break;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _AmbientParticlePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.effectType != effectType ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.secondaryColor != secondaryColor;
  }
}
