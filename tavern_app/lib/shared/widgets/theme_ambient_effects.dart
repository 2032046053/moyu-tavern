import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/platform/desktop_window_helper.dart';
import '../../core/theme/tavern_theme.dart';

/// 主题动态氛围特效强度档位
enum AmbientEffectLevel {
  minimal, // 极简节能（暂停粒子动画，仅留纯净画面）
  standard, // 精致标准（默认：平衡细腻观感与低功耗）
  vivid, // 华丽盛放（更丰富景深粒子 + 极光/余晖光束）
}

extension AmbientEffectLevelMeta on AmbientEffectLevel {
  String get label => switch (this) {
        AmbientEffectLevel.minimal => '极简',
        AmbientEffectLevel.standard => '精致',
        AmbientEffectLevel.vivid => '华丽',
      };

  String get fullLabel => switch (this) {
        AmbientEffectLevel.minimal => '极简节能（关闭粒子）',
        AmbientEffectLevel.standard => '精致标准（推荐）',
        AmbientEffectLevel.vivid => '华丽盛放（全光影特效）',
      };

  double get densityScale => switch (this) {
        AmbientEffectLevel.minimal => 0.0,
        AmbientEffectLevel.standard => 1.0,
        AmbientEffectLevel.vivid => 1.65,
      };
}

/// 8 系电影级二次元主题动态氛围特效类型
enum ThemeAmbientEffectType {
  petals, // 樱吹雪：贝塞尔缺口樱瓣 3D 翻滚 + 柔光散景
  crimsonPetals, // 绯夜玫瑰：暗红丝绒花瓣 + 鎏金微芒
  stardust, // 星轨极光：极光柔光晕染 + 四芒星钻 + 升腾星尘
  snowfall, // 冰晶雪境：真实六角雪花结晶 + 远近景深飘雪
  nightRain, // 雨夜微岚：斜落渐变银丝冷雨 + 底部水雾微澜
  cyberGlow, // 霓虹电光：赛博斜向数据光束 + 旋转电光棱晶 + 发光光斑
  sacredFeathers, // 光羽圣辉：立体羽翼漂浮 + 圣金光环微芒
  sunsetFireflies, // 暮色流萤：丁达尔余晖光束 + 暖金呼吸萤火
  none, // 纯净护眼无特效
}

/// 电影级二次元动态氛围特效层（纯 CustomPainter，全 IgnorePointer，60fps 丝滑低耗）
class ThemeAmbientOverlay extends StatefulWidget {
  const ThemeAmbientOverlay({
    super.key,
    required this.effectType,
    required this.primaryColor,
    required this.secondaryColor,
    this.particleCount = 20,
    this.isDark = false,
    this.level = AmbientEffectLevel.standard,
    this.enableAtmosphericGlow = true,
  });

  final ThemeAmbientEffectType effectType;
  final Color primaryColor;
  final Color secondaryColor;
  final int particleCount;
  final bool isDark;
  final AmbientEffectLevel level;
  final bool enableAtmosphericGlow;

  @override
  State<ThemeAmbientOverlay> createState() => _ThemeAmbientOverlayState();
}

class _ThemeAmbientOverlayState extends State<ThemeAmbientOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  bool get _shouldAnimate =>
      widget.effectType != ThemeAmbientEffectType.none &&
      widget.level != AmbientEffectLevel.minimal &&
      !desktopResizingNotifier.value &&
      !_isWidgetTest;

  void _syncAnimationState() {
    if (!_shouldAnimate) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 22),
      value: 0.28,
    );
    desktopResizingNotifier.addListener(_syncAnimationState);
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant ThemeAmbientOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimationState();
  }

  @override
  void dispose() {
    desktopResizingNotifier.removeListener(_syncAnimationState);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.effectType == ThemeAmbientEffectType.none ||
        widget.level == AmbientEffectLevel.minimal) {
      return const SizedBox.shrink();
    }
    final effectiveCount =
        (widget.particleCount * widget.level.densityScale).round().clamp(6, 48);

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
                particleCount: effectiveCount,
                isDark: widget.isDark,
                vivid: widget.level == AmbientEffectLevel.vivid,
                enableAtmosphericGlow: widget.enableAtmosphericGlow,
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
    required this.vivid,
    required this.enableAtmosphericGlow,
  });

  final double progress;
  final ThemeAmbientEffectType effectType;
  final Color primaryColor;
  final Color secondaryColor;
  final int particleCount;
  final bool isDark;
  final bool vivid;
  final bool enableAtmosphericGlow;

  double _seeded(int idx, int salt) {
    final x = math.sin((idx + 1) * 12.9898 + salt * 78.233) * 43758.5453;
    return x - x.floorToDouble();
  }

  /// 极轻量的顶角极光/丁达尔柔光氛围层（随呼吸周期缓慢流动）
  void _paintAtmosphericGlow(Canvas canvas, Size size) {
    if (!enableAtmosphericGlow) return;
    final breath = 0.5 + 0.5 * math.sin(progress * math.pi * 2);
    final boost = vivid ? 1.38 : 1.0;

    switch (effectType) {
      case ThemeAmbientEffectType.stardust:
      case ThemeAmbientEffectType.snowfall:
        // 顶部柔和极光带
        final rect = Rect.fromLTWH(0, 0, size.width, size.height * 0.42);
        final shift = math.sin(progress * math.pi * 2) * 0.22;
        final shader = LinearGradient(
          begin: Alignment(-0.8 + shift, -1.0),
          end: Alignment(0.8 + shift, 1.0),
          colors: [
            primaryColor.withOpacityCompat((isDark ? 0.14 : 0.09) * boost * (0.75 + 0.25 * breath)),
            secondaryColor.withOpacityCompat((isDark ? 0.10 : 0.06) * boost),
            Colors.transparent,
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(rect);
        canvas.drawRect(rect, Paint()..shader = shader);
        break;

      case ThemeAmbientEffectType.sunsetFireflies:
      case ThemeAmbientEffectType.petals:
        // 右上斜向丁达尔余晖/日光轻芒
        final rayPaint = Paint()
          ..shader = RadialGradient(
            center: Alignment(0.75 - 0.12 * breath, -0.85),
            radius: 1.05,
            colors: [
              secondaryColor.withOpacityCompat((isDark ? 0.16 : 0.14) * boost),
              primaryColor.withOpacityCompat((isDark ? 0.08 : 0.06) * boost),
              Colors.transparent,
            ],
            stops: const [0.0, 0.42, 1.0],
          ).createShader(Offset.zero & size);
        canvas.drawRect(Offset.zero & size, rayPaint);
        break;

      case ThemeAmbientEffectType.cyberGlow:
        // 双角霓虹电光漫反射
        final leftGlow = Paint()
          ..shader = RadialGradient(
            center: Alignment(-0.9, -0.6 + 0.15 * breath),
            radius: 0.9,
            colors: [
              primaryColor.withOpacityCompat((isDark ? 0.14 : 0.08) * boost),
              Colors.transparent,
            ],
          ).createShader(Offset.zero & size);
        final rightGlow = Paint()
          ..shader = RadialGradient(
            center: Alignment(0.95, 0.55 - 0.15 * breath),
            radius: 0.85,
            colors: [
              secondaryColor.withOpacityCompat((isDark ? 0.13 : 0.07) * boost),
              Colors.transparent,
            ],
          ).createShader(Offset.zero & size);
        canvas.drawRect(Offset.zero & size, leftGlow);
        canvas.drawRect(Offset.zero & size, rightGlow);
        break;

      case ThemeAmbientEffectType.crimsonPetals:
      case ThemeAmbientEffectType.sacredFeathers:
      case ThemeAmbientEffectType.nightRain:
        final cornerGlow = Paint()
          ..shader = RadialGradient(
            center: const Alignment(0.0, -0.95),
            radius: 0.95,
            colors: [
              primaryColor.withOpacityCompat((isDark ? 0.13 : 0.07) * boost * (0.8 + 0.2 * breath)),
              Colors.transparent,
            ],
          ).createShader(Offset.zero & size);
        canvas.drawRect(Offset.zero & size, cornerGlow);
        break;

      case ThemeAmbientEffectType.none:
        break;
    }
  }

  /// 绘制带尖端微缺口的精致贝塞尔樱花/玫瑰花瓣
  void _drawSakuraPetal(
    Canvas canvas,
    double w,
    double h,
    Color color,
    double alpha,
    bool isRose,
  ) {
    final path = Path();
    if (isRose) {
      // 丝绒心形玫瑰瓣
      path.moveTo(0, -h * 0.55);
      path.cubicTo(w * 0.65, -h * 0.72, w * 0.78, h * 0.18, 0, h * 0.62);
      path.cubicTo(-w * 0.78, h * 0.18, -w * 0.65, -h * 0.72, 0, -h * 0.55);
    } else {
      // 经典樱花缺口花瓣
      path.moveTo(0, h * 0.58);
      path.cubicTo(w * 0.75, h * 0.25, w * 0.68, -h * 0.48, w * 0.18, -h * 0.58);
      path.lineTo(0, -h * 0.34); // 花瓣尖端经典小缺口
      path.lineTo(-w * 0.18, -h * 0.58);
      path.cubicTo(-w * 0.68, -h * 0.48, -w * 0.75, h * 0.25, 0, h * 0.58);
    }
    path.close();

    final rect = Rect.fromCenter(center: Offset.zero, width: w * 1.4, height: h * 1.3);
    final fill = Paint()
      ..isAntiAlias = true
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.lerp(color, Colors.white, isRose ? 0.18 : 0.45)!
              .withOpacityCompat(alpha),
          color.withOpacityCompat(alpha * 0.92),
        ],
      ).createShader(rect);
    canvas.drawPath(path, fill);

    // 极细腻花脉亮边
    final rim = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.55
      ..color = Colors.white.withOpacityCompat(alpha * 0.45);
    canvas.drawPath(path, rim);
  }

  /// 绘制真实 6 轴对称冰晶雪花
  void _drawSnowCrystal(
    Canvas canvas,
    Offset center,
    double radius,
    double rot,
    Color color,
    double alpha,
  ) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(rot);

    final stroke = Paint()
      ..isAntiAlias = true
      ..color = color.withOpacityCompat(alpha)
      ..strokeWidth = math.max(0.75, radius * 0.14)
      ..strokeCap = StrokeCap.round;

    for (var arm = 0; arm < 6; arm++) {
      final angle = arm * math.pi / 3;
      final cosA = math.cos(angle);
      final sinA = math.sin(angle);
      canvas.drawLine(
        Offset.zero,
        Offset(cosA * radius, sinA * radius),
        stroke,
      );
      // 精致分叉晶枝
      final midX = cosA * radius * 0.58;
      final midY = sinA * radius * 0.58;
      final branch = radius * 0.34;
      for (final sign in const [-1.0, 1.0]) {
        final bAng = angle + sign * 0.62;
        canvas.drawLine(
          Offset(midX, midY),
          Offset(midX + math.cos(bAng) * branch, midY + math.sin(bAng) * branch),
          stroke,
        );
      }
    }
    // 中心晶核高光
    canvas.drawCircle(
      Offset.zero,
      radius * 0.22,
      Paint()..color = Colors.white.withOpacityCompat(alpha * 0.85),
    );
    canvas.restore();
  }

  /// 绘制四芒星钻（带有柔和中心光晕与锐利星芒）
  void _drawFourPointStar(
    Canvas canvas,
    Offset center,
    double r,
    Color color,
    double alpha,
  ) {
    // 柔和外光晕
    canvas.drawCircle(
      center,
      r * 1.45,
      Paint()..color = color.withOpacityCompat(alpha * 0.18),
    );

    final path = Path()
      ..moveTo(center.dx, center.dy - r)
      ..quadraticBezierTo(center.dx, center.dy, center.dx + r, center.dy)
      ..quadraticBezierTo(center.dx, center.dy, center.dx, center.dy + r)
      ..quadraticBezierTo(center.dx, center.dy, center.dx - r, center.dy)
      ..quadraticBezierTo(center.dx, center.dy, center.dx, center.dy - r)
      ..close();

    canvas.drawPath(
      path,
      Paint()
        ..isAntiAlias = true
        ..color = Color.lerp(color, Colors.white, 0.52)!.withOpacityCompat(alpha),
    );
  }

  /// 绘制轻盈飘落光羽
  void _drawFeather(
    Canvas canvas,
    double length,
    Color color,
    double alpha,
  ) {
    final w = length * 0.36;
    final path = Path()
      ..moveTo(0, -length * 0.55)
      ..cubicTo(w, -length * 0.22, w * 0.85, length * 0.28, 0, length * 0.55)
      ..cubicTo(-w * 0.85, length * 0.28, -w, -length * 0.22, 0, -length * 0.55)
      ..close();
    final rect = Rect.fromCenter(center: Offset.zero, width: w * 2, height: length * 1.2);
    canvas.drawPath(
      path,
      Paint()
        ..isAntiAlias = true
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withOpacityCompat(alpha * 0.95),
            color.withOpacityCompat(alpha * 0.78),
            color.withOpacityCompat(alpha * 0.18),
          ],
        ).createShader(rect),
    );
    // 中心羽轴细线
    canvas.drawLine(
      Offset(0, -length * 0.48),
      Offset(0, length * 0.62),
      Paint()
        ..color = Colors.white.withOpacityCompat(alpha * 0.72)
        ..strokeWidth = 0.75
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || effectType == ThemeAmbientEffectType.none) return;

    _paintAtmosphericGlow(canvas, size);
    final paint = Paint()..isAntiAlias = true;
    final boostAlpha = vivid ? 1.16 : 1.0;

    for (var i = 0; i < particleCount; i++) {
      final seedX = _seeded(i, 1);
      final seedY = _seeded(i, 2);
      final depth = 0.45 + _seeded(i, 4) * 0.95; // 景深层次：前景更大更快，远景更柔更慢
      final speed = (0.55 + _seeded(i, 3) * 0.85) * (0.7 + 0.3 * depth);
      final phase = _seeded(i, 5) * math.pi * 2;
      final useSecondary = i % 3 == 0;
      final baseColor = useSecondary ? secondaryColor : primaryColor;

      switch (effectType) {
        case ThemeAmbientEffectType.petals:
        case ThemeAmbientEffectType.crimsonPetals:
          final isRose = effectType == ThemeAmbientEffectType.crimsonPetals;
          final yNorm = (seedY + progress * speed) % 1.18 - 0.09;
          final driftX = progress * (isRose ? 0.14 : 0.22) * depth;
          final sway =
              math.sin(progress * math.pi * 4 + phase) * (20 * depth);
          final x = ((seedX + driftX) * size.width + sway) % (size.width + 32) - 16;
          final y = yNorm * size.height;

          // 每 5 个中留 1 个作为柔光景深散景大圆斑
          if (i % 5 == 0) {
            final pulse = 0.55 + 0.45 * math.sin(progress * math.pi * 4 + phase);
            final r = (8.0 + 10.0 * depth) * (vivid ? 1.15 : 0.95);
            paint.color = baseColor.withOpacityCompat(
              ((isDark ? 0.11 : 0.085) * pulse * boostAlpha).clamp(0.0, 0.28),
            );
            canvas.drawCircle(Offset(x, y), r, paint);
            break;
          }

          final rot = progress * math.pi * 3 * (i.isEven ? 1 : -1) + phase;
          final flipScale = 0.42 + 0.58 * math.cos(progress * math.pi * 5 + phase).abs();
          final alpha = ((isDark ? 0.66 : 0.54) *
                  (0.68 + 0.32 * math.sin(progress * math.pi * 2 + phase)) *
                  boostAlpha)
              .clamp(0.0, 0.88);

          canvas.save();
          canvas.translate(x, y);
          canvas.rotate(rot);
          canvas.scale(1.0, flipScale);
          _drawSakuraPetal(
            canvas,
            8.2 * depth,
            10.8 * depth,
            baseColor,
            alpha,
            isRose,
          );
          canvas.restore();
          break;

        case ThemeAmbientEffectType.stardust:
          final yNorm = 1.08 - ((seedY + progress * speed * 0.68) % 1.16);
          final drift =
              math.cos(progress * math.pi * 2 + phase) * (12 * depth);
          final x = (seedX * size.width + drift).clamp(-10.0, size.width + 10.0);
          final y = yNorm * size.height;
          final twinkle =
              0.30 + 0.70 * (0.5 + 0.5 * math.sin(progress * math.pi * 10 + phase));
          final alpha = ((isDark ? 0.84 : 0.62) * twinkle * boostAlpha).clamp(0.0, 0.95);

          if (i % 3 == 0) {
            _drawFourPointStar(
              canvas,
              Offset(x, y),
              (4.2 + 4.4 * depth) * (0.82 + 0.25 * twinkle),
              baseColor,
              alpha,
            );
          } else {
            final r = (1.3 + 2.0 * depth) * (0.8 + 0.25 * twinkle);
            paint.color = baseColor.withOpacityCompat(alpha * 0.24);
            canvas.drawCircle(Offset(x, y), r * 2.4, paint);
            paint.color =
                Color.lerp(baseColor, Colors.white, 0.45)!.withOpacityCompat(alpha);
            canvas.drawCircle(Offset(x, y), r, paint);
          }
          break;

        case ThemeAmbientEffectType.snowfall:
          final yNorm = (seedY + progress * speed * 0.78) % 1.14 - 0.07;
          final sway =
              math.sin(progress * math.pi * 3 + phase) * (16 * depth);
          final x = (seedX * size.width + sway) % (size.width + 24) - 12;
          final y = yNorm * size.height;
          final snowColor = isDark
              ? Color.lerp(Colors.white, baseColor, 0.22)!
              : Color.lerp(baseColor, Colors.white, 0.25)!;
          final alpha = ((isDark ? 0.68 : 0.56) *
                  (0.6 + 0.4 * _seeded(i, 6)) *
                  boostAlpha)
              .clamp(0.0, 0.88);

          if (i % 3 == 0) {
            final rot = progress * math.pi * 2 * (i.isEven ? 1 : -1) + phase;
            _drawSnowCrystal(
              canvas,
              Offset(x, y),
              4.2 + 4.0 * depth,
              rot,
              snowColor,
              alpha,
            );
          } else {
            final r = 1.4 + 2.3 * depth;
            paint.color = snowColor.withOpacityCompat(alpha * 0.30);
            canvas.drawCircle(Offset(x, y), r * 2.1, paint);
            paint.color = snowColor.withOpacityCompat(alpha);
            canvas.drawCircle(Offset(x, y), r, paint);
          }
          break;

        case ThemeAmbientEffectType.nightRain:
          // 雨夜浪客专属：斜飞冷雨丝 + 底部微芒雨雾
          final rainSpeed = speed * 2.4;
          final yNorm = (seedY + progress * rainSpeed) % 1.25 - 0.15;
          final xBase = (seedX * size.width - yNorm * size.height * 0.18) %
              (size.width + 40);
          final x = xBase < -20 ? xBase + size.width + 40 : xBase;
          final y = yNorm * size.height;
          final len = 18.0 + 26.0 * depth;
          final dx = -len * 0.18;
          final alpha = ((isDark ? 0.44 : 0.34) *
                  (0.55 + 0.45 * _seeded(i, 7)) *
                  boostAlpha)
              .clamp(0.0, 0.72);
          final dropColor =
              i % 4 == 0 ? primaryColor : (isDark ? const Color(0xFFD6E4FA) : secondaryColor);

          final p1 = Offset(x, y);
          final p2 = Offset(x + dx, y + len);
          final rainPaint = Paint()
            ..isAntiAlias = true
            ..strokeWidth = 0.7 + 0.65 * depth
            ..strokeCap = StrokeCap.round
            ..shader = LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [
                dropColor.withOpacityCompat(0.0),
                dropColor.withOpacityCompat(alpha),
              ],
            ).createShader(Rect.fromPoints(p1, p2));
          canvas.drawLine(p1, p2, rainPaint);
          break;

        case ThemeAmbientEffectType.cyberGlow:
          final yNorm = 1.12 - ((seedY + progress * speed * 0.72) % 1.24);
          final x = seedX * size.width +
              math.sin(progress * math.pi * 2 + phase) * 14;
          final y = yNorm * size.height;
          final pulse = 0.52 + 0.48 * math.sin(progress * math.pi * 6 + phase);
          final alpha = ((isDark ? 0.74 : 0.50) * pulse * boostAlpha).clamp(0.0, 0.90);

          if (i % 4 == 0) {
            // 赛博霓虹竖向流光数据条
            final barH = 16.0 + 22.0 * depth;
            final p1 = Offset(x, y);
            final p2 = Offset(x, y + barH);
            canvas.drawLine(
              p1,
              p2,
              Paint()
                ..strokeWidth = 1.4
                ..strokeCap = StrokeCap.round
                ..shader = LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    baseColor.withOpacityCompat(alpha),
                    baseColor.withOpacityCompat(0.0),
                  ],
                ).createShader(Rect.fromPoints(p1, p2)),
            );
          } else if (i % 3 == 0) {
            // 旋转霓虹菱晶
            final r = 2.6 + 2.8 * depth;
            canvas.save();
            canvas.translate(x, y);
            canvas.rotate(progress * math.pi * 4 + phase);
            paint.color = baseColor.withOpacityCompat(alpha * 0.28);
            canvas.drawCircle(Offset.zero, r * 2.2, paint);
            paint
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.0
              ..color = baseColor.withOpacityCompat(alpha);
            canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: r * 1.5, height: r * 1.5), paint);
            paint.style = PaintingStyle.fill;
            canvas.restore();
          } else {
            final r = 4.2 + 7.2 * depth;
            paint.color = baseColor.withOpacityCompat((isDark ? 0.18 : 0.13) * pulse * boostAlpha);
            canvas.drawCircle(Offset(x, y), r, paint);
            paint.color = Colors.white.withOpacityCompat(alpha * 0.8);
            canvas.drawCircle(Offset(x, y), r * 0.24, paint);
          }
          break;

        case ThemeAmbientEffectType.sacredFeathers:
          final yNorm = (seedY + progress * speed * 0.65) % 1.18 - 0.09;
          final sway =
              math.sin(progress * math.pi * 3 + phase) * (24 * depth);
          final x = (seedX * size.width + sway) % (size.width + 36) - 18;
          final y = yNorm * size.height;
          final alpha = ((isDark ? 0.72 : 0.56) *
                  (0.65 + 0.35 * math.sin(progress * math.pi * 4 + phase)) *
                  boostAlpha)
              .clamp(0.0, 0.90);

          if (i % 3 == 0) {
            final rot = math.sin(progress * math.pi * 3 + phase) * 0.65 + (i.isEven ? 0.28 : -0.28);
            canvas.save();
            canvas.translate(x, y);
            canvas.rotate(rot);
            _drawFeather(canvas, 14.0 + 10.0 * depth, baseColor, alpha);
            canvas.restore();
          } else {
            _drawFourPointStar(
              canvas,
              Offset(x, y),
              3.2 + 3.0 * depth,
              useSecondary ? secondaryColor : const Color(0xFFFDE68A),
              alpha * 0.85,
            );
          }
          break;

        case ThemeAmbientEffectType.sunsetFireflies:
          // 柔和漂浮呼吸萤火 + 暖色散景
          final yNorm = 1.08 - ((seedY + progress * speed * 0.48) % 1.16);
          final swayX = math.sin(progress * math.pi * 3 + phase) * (22 * depth);
          final swayY = math.cos(progress * math.pi * 2 + phase) * (8 * depth);
          final x = (seedX * size.width + swayX).clamp(-12.0, size.width + 12.0);
          final y = yNorm * size.height + swayY;
          final glow = 0.35 + 0.65 * (0.5 + 0.5 * math.sin(progress * math.pi * 6 + phase));
          final r = 2.0 + 3.2 * depth;
          final fireflyColor = i % 2 == 0
              ? Color.lerp(secondaryColor, const Color(0xFFFFE49E), 0.55)!
              : primaryColor;
          final alpha = ((isDark ? 0.82 : 0.60) * glow * boostAlpha).clamp(0.0, 0.92);

          // 三层柔光晕染（萤火氛围精髓）
          paint.color = fireflyColor.withOpacityCompat(alpha * 0.14);
          canvas.drawCircle(Offset(x, y), r * 3.8, paint);
          paint.color = fireflyColor.withOpacityCompat(alpha * 0.34);
          canvas.drawCircle(Offset(x, y), r * 1.9, paint);
          paint.color = Colors.white.withOpacityCompat(alpha * 0.95);
          canvas.drawCircle(Offset(x, y), r * 0.65, paint);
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
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.particleCount != particleCount ||
        oldDelegate.vivid != vivid;
  }
}

/// 2.5D 立绘 / 壁纸微呼吸律动容器
/// 仅对静态立绘/壁纸施加极其轻柔的 9 秒周期微幅缩放（1.00~1.032）与微距漂移，
/// 赋予静态插画类似 Live2D 待机的生命感，同时保持 GPU 矩阵变换零重绘开销。
class LivingPortraitMotion extends StatefulWidget {
  const LivingPortraitMotion({
    super.key,
    required this.child,
    this.enabled = true,
    this.maxScale = 1.032,
    this.maxOffsetY = 3.5,
  });

  final Widget child;
  final bool enabled;
  final double maxScale;
  final double maxOffsetY;

  @override
  State<LivingPortraitMotion> createState() => _LivingPortraitMotionState();
}

class _LivingPortraitMotionState extends State<LivingPortraitMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  bool get _shouldAnimate => widget.enabled && !_isWidgetTest;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 10),
    );
    if (_shouldAnimate) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant LivingPortraitMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_shouldAnimate) {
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
    if (!_shouldAnimate) {
      return widget.child;
    }
    return ClipRect(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          child: widget.child,
          builder: (context, child) {
            final t = _controller.value * math.pi * 2;
            // 基础缩放略大于 1.015，确保轻微位移时四周绝不露白边
            final baseScale = 1.016;
            final scaleDelta = (widget.maxScale - 1.0) * 0.5;
            final scale = baseScale + scaleDelta * (0.5 + 0.5 * math.sin(t));
            final dy = math.sin(t) * widget.maxOffsetY;
            final dx = math.cos(t * 0.5) * (widget.maxOffsetY * 0.45);
            return Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.scale(
                scale: scale,
                alignment: const Alignment(0, -0.25),
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }
}
