import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../core/motion/tavern_motion_policy.dart';
import '../../core/platform/desktop_window_helper.dart';
import '../../core/theme/tavern_theme.dart';
import '../../features/characters/domain/portrait_media.dart';
import 'tavern_portrait_image.dart';
import 'theme_ambient_effects.dart';

/// 全站统一滚动交互：在桌面网页端额外放行鼠标左键拖拽，让所有横向/纵向列表在电脑端也可像手机触屏一样丝滑拖动
class TavernScrollBehavior extends MaterialScrollBehavior {
  const TavernScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      };
}

bool _isInWidgetTest() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

/// 桌面端专属：星穹光波主题换装转场 + 顶部高定琉璃铭牌浮岛
/// - 监听 [preset] 变化，在电脑大屏上触发主题双色极光涟漪扩散、飘散四芒星尘与风格铭牌提示
/// - 手机小屏不加载，测试环境安全静默，不阻挡任何点击交互
class DesktopThemeTransitionOverlay extends StatefulWidget {
  const DesktopThemeTransitionOverlay({
    super.key,
    required this.preset,
    required this.effectLevel,
  });

  final TavernThemePreset preset;
  final AmbientEffectLevel effectLevel;

  @override
  State<DesktopThemeTransitionOverlay> createState() =>
      _DesktopThemeTransitionOverlayState();
}

class _DesktopThemeTransitionOverlayState
    extends State<DesktopThemeTransitionOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  TavernThemePreset? _announcingPreset;
  int _seed = 1;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2100),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _announcingPreset = null);
        }
      });
  }

  @override
  void didUpdateWidget(covariant DesktopThemeTransitionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preset != widget.preset) {
      _announcingPreset = widget.preset;
      _seed++;
      if (!_isInWidgetTest()) {
        _controller.forward(from: 0.0);
      } else {
        // 测试环境中不留永动动画，仅更新状态供断言验证
        _controller.value = 0.35;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activePreset = _announcingPreset;
    if (activePreset == null) return const SizedBox.shrink();

    final tokens = tokensForPreset(activePreset);
    final showWave = widget.effectLevel != AmbientEffectLevel.minimal;

    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          // 铭牌入场(0..0.14)、停留(0.14..0.76)、柔隐退场(0.76..1.0)
          double bannerOpacity;
          double bannerDy;
          if (t < 0.14) {
            final u = Curves.easeOutCubic.transform(t / 0.14);
            bannerOpacity = u;
            bannerDy = (1.0 - u) * -18.0;
          } else if (t < 0.76) {
            bannerOpacity = 1.0;
            bannerDy = 0.0;
          } else {
            final u = Curves.easeInCubic.transform((t - 0.76) / 0.24);
            bannerOpacity = 1.0 - u;
            bannerDy = -u * 14.0;
          }

          final isVideo =
              PortraitMediaTypeExt.inferFromUrl(activePreset.bannerAsset) ==
                  PortraitMediaType.video;
          final isDynamic =
              PortraitMediaTypeExt.inferFromUrl(activePreset.bannerAsset)
                  .isDynamic;

          return Stack(
            fit: StackFit.expand,
            children: [
              // 1. 全屏双色极光涟漪 + 放射四芒星尘波（前 48% 时长绽放并消散）
              if (showWave && t < 0.56)
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _ThemeRippleWavePainter(
                      progress: (t / 0.56).clamp(0.0, 1.0),
                      primary: tokens.accent,
                      secondary: tokens.secondaryAccent,
                      isDark: tokens.isDark,
                      seed: _seed,
                    ),
                  ),
                ),

              // 2. 顶部居中高定琉璃主题切换铭牌浮岛（含高清主题圆章 + 双色流光进度细丝）
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Opacity(
                      opacity: bannerOpacity.clamp(0.0, 1.0),
                      child: Transform.translate(
                        offset: Offset(0, bannerDy),
                        child: Container(
                          key: const Key('desktop_theme_transition_banner'),
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            color: (tokens.isDark
                                    ? const Color(0xEB131022)
                                    : const Color(0xF5FFF8FB))
                                .withOpacityCompat(0.94),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: tokens.accent.withOpacityCompat(0.72),
                              width: 1.25,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: tokens.accent.withOpacityCompat(0.36),
                                blurRadius: 30,
                                spreadRadius: 1,
                                offset: const Offset(0, 8),
                              ),
                              BoxShadow(
                                color: Colors.black.withOpacityCompat(0.22),
                                blurRadius: 18,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Stack(
                            alignment: Alignment.bottomCenter,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  8.5,
                                  16,
                                  10,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    // 主题高清实景微缩圆章
                                    Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: tokens.accent,
                                          width: 1.4,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: tokens.accent
                                                .withOpacityCompat(0.55),
                                            blurRadius: 8,
                                          ),
                                        ],
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: TavernPortraitImage(
                                        source: activePreset.bannerAsset,
                                        enableVideo: false,
                                        enableAnimation: false,
                                        enableLive2d: false,
                                        maxDecodeWidth: 160,
                                        alignment:
                                            activePreset.wallpaperAlignment,
                                        fallbackColors: [
                                          tokens.accent,
                                          tokens.secondaryAccent,
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 9),
                                    Text(
                                      '风格切换 · ${activePreset.fullTitle}',
                                      style: TextStyle(
                                        fontSize: 12.6,
                                        fontWeight: FontWeight.w800,
                                        color: tokens.primaryText,
                                        letterSpacing: 0.3,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    if (isDynamic) ...[
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              tokens.accent,
                                              tokens.secondaryAccent,
                                            ],
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          isVideo ? '动态 MP4' : '动态 WebP',
                                          style: const TextStyle(
                                            fontSize: 11.0,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7.5,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tokens.accent.withOpacityCompat(
                                          tokens.isDark ? 0.22 : 0.14,
                                        ),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        activePreset.effectBadgeLabel,
                                        style: TextStyle(
                                          fontSize: 11.6,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // 底部双色流光倒计时进度细丝
                              Positioned(
                                left: 16,
                                right: 16,
                                bottom: 0,
                                height: 2.2,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: FractionallySizedBox(
                                    widthFactor: (1.0 - t).clamp(0.0, 1.0),
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        gradient: LinearGradient(
                                          colors: [
                                            tokens.accent,
                                            tokens.secondaryAccent,
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ThemeRippleWavePainter extends CustomPainter {
  const _ThemeRippleWavePainter({
    required this.progress,
    required this.primary,
    required this.secondary,
    required this.isDark,
    required this.seed,
  });

  final double progress;
  final Color primary;
  final Color secondary;
  final bool isDark;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final eased = Curves.easeOutQuart.transform(progress);
    final fade = (1.0 - Curves.easeInQuad.transform(progress)).clamp(0.0, 1.0);
    if (fade <= 0.005) return;

    final center = Offset(size.width * 0.5, size.height * 0.44);
    final maxR =
        math.sqrt(size.width * size.width + size.height * size.height) * 0.68;

    // 1. 柔和主题极光闪幕
    final flashAlpha = (math.sin(progress * math.pi) * (isDark ? 0.16 : 0.12))
        .clamp(0.0, 0.2);
    final flashPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          primary.withOpacityCompat(flashAlpha),
          secondary.withOpacityCompat(flashAlpha * 0.5),
          Colors.transparent,
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: maxR * (0.3 + eased * 0.85)));
    canvas.drawRect(Offset.zero & size, flashPaint);

    // 2. 全屏 45° 斜向棱镜虹彩光幕扫掠（桌面换肤专属主机级切幕光带）
    final sweepPos = -0.35 + eased * 1.70;
    final sweepAlpha = (math.sin(progress * math.pi) * (isDark ? 0.22 : 0.18))
        .clamp(0.0, 0.26);
    if (sweepAlpha > 0.005) {
      final sweepPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment(-1.0 + sweepPos * 1.4, -1.0),
          end: Alignment(0.2 + sweepPos * 1.4, 1.0),
          stops: const [0.0, 0.36, 0.50, 0.64, 1.0],
          colors: [
            Colors.transparent,
            primary.withOpacityCompat(sweepAlpha * 0.72),
            Colors.white.withOpacityCompat(sweepAlpha),
            secondary.withOpacityCompat(sweepAlpha * 0.78),
            Colors.transparent,
          ],
        ).createShader(Offset.zero & size);
      canvas.drawRect(Offset.zero & size, sweepPaint);
    }

    // 3. 主次双层星环扩散波纹
    final r1 = maxR * eased;
    final r2 = maxR * (eased * 0.78);
    if (r1 > 4) {
      final ringPaint1 = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (2.8 * fade + 0.6)
        ..color = primary.withOpacityCompat(0.58 * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
      canvas.drawCircle(center, r1, ringPaint1);
    }
    if (r2 > 4) {
      final ringPaint2 = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (1.7 * fade + 0.4)
        ..color = secondary.withOpacityCompat(0.48 * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5);
      canvas.drawCircle(center, r2, ringPaint2);
    }

    // 4. 沿波峰放射飘散的四芒星钻微粒
    final rng = math.Random(seed * 97 + 13);
    for (var i = 0; i < 26; i++) {
      final angle = (i / 26.0) * math.pi * 2.0 + rng.nextDouble() * 0.25;
      final speedScale = 0.72 + rng.nextDouble() * 0.42;
      final dist = maxR * 0.88 * eased * speedScale;
      final pt = Offset(
        center.dx + math.cos(angle) * dist,
        center.dy + math.sin(angle) * dist,
      );
      if (pt.dx < -16 ||
          pt.dx > size.width + 16 ||
          pt.dy < -16 ||
          pt.dy > size.height + 16) {
        continue;
      }
      final starR = (2.8 + rng.nextDouble() * 3.4) * (0.4 + 0.6 * fade);
      final color = (i.isEven ? primary : secondary)
          .withOpacityCompat((0.78 * fade).clamp(0.0, 1.0));
      _drawFourPointStar(canvas, pt, starR, color);
    }
  }

  @override
  bool shouldRepaint(covariant _ThemeRippleWavePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.primary != primary ||
      oldDelegate.seed != seed;
}

class _CursorSpark {
  _CursorSpark({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.radius,
    required this.bornMs,
    required this.lifeMs,
    required this.useSecondary,
    required this.isStar,
  });

  final double x;
  final double y;
  final double vx;
  final double vy;
  final double radius;
  final int bornMs;
  final int lifeMs;
  final bool useSecondary;
  final bool isStar;
}

/// 桌面端专属：鼠标指针环境追光灯 + 主题色四芒星尘微粒拖尾
/// - 完全基于 [Listener] 透传指针事件，零点击拦截
/// - 鼠标静止后自动休眠停止 Ticker（静止 0% GPU/CPU 占用）
class DesktopCursorAuraOverlay extends StatefulWidget {
  const DesktopCursorAuraOverlay({
    super.key,
    required this.primaryColor,
    required this.secondaryColor,
    required this.isDark,
    required this.effectLevel,
    required this.child,
  });

  final Color primaryColor;
  final Color secondaryColor;
  final bool isDark;
  final AmbientEffectLevel effectLevel;
  final Widget child;

  @override
  State<DesktopCursorAuraOverlay> createState() =>
      _DesktopCursorAuraOverlayState();
}

class _DesktopCursorAuraOverlayState extends State<DesktopCursorAuraOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ticker;
  final List<_CursorSpark> _sparks = <_CursorSpark>[];
  final math.Random _rng = math.Random(2026);
  Offset? _cursorPos;
  Offset? _lastSparkPos;
  int _lastEmitMs = 0;

  bool get _enabled =>
      !_isInWidgetTest() && widget.effectLevel != AmbientEffectLevel.minimal;

  @override
  void initState() {
    super.initState();
    _ticker = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..addListener(_onTick);
  }

  void _onTick() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _sparks.removeWhere((s) => now - s.bornMs >= s.lifeMs);
    if (_sparks.isEmpty && _ticker.isAnimating) {
      _ticker.stop();
    }
    if (mounted) setState(() {});
  }

  void _handlePointerMove(Offset localPos) {
    if (!_enabled ||
        desktopResizingNotifier.value ||
        !TavernMotionPolicy.shouldAnimateCinemaFx(context)) {
      if (_ticker.isAnimating) _ticker.stop();
      return;
    }
    _cursorPos = localPos;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _lastSparkPos;
    final movedDist = last == null ? 999.0 : (localPos - last).distance;
    final minInterval =
        widget.effectLevel == AmbientEffectLevel.vivid ? 28 : 44;
    final maxSparks = widget.effectLevel == AmbientEffectLevel.vivid ? 24 : 14;

    if (movedDist >= 14.0 && now - _lastEmitMs >= minInterval) {
      _lastSparkPos = localPos;
      _lastEmitMs = now;
      final angle = _rng.nextDouble() * math.pi * 2.0;
      final speed = 10.0 + _rng.nextDouble() * 20.0;
      _sparks.add(
        _CursorSpark(
          x: localPos.dx + (_rng.nextDouble() - 0.5) * 8.0,
          y: localPos.dy + (_rng.nextDouble() - 0.5) * 8.0,
          vx: math.cos(angle) * speed,
          vy: math.sin(angle) * speed - 12.0,
          radius: 1.8 + _rng.nextDouble() * 2.8,
          bornMs: now,
          lifeMs: 480 + _rng.nextInt(260),
          useSecondary: _rng.nextBool(),
          isStar: _rng.nextDouble() < 0.58,
        ),
      );
      if (_sparks.length > maxSparks) {
        _sparks.removeAt(0);
      }
      if (!_ticker.isAnimating) {
        _ticker.repeat();
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return widget.child;
    return MouseRegion(
      opaque: false,
      onExit: (_) {
        if (_cursorPos != null) {
          setState(() => _cursorPos = null);
        }
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerHover: (e) => _handlePointerMove(e.localPosition),
        onPointerMove: (e) => _handlePointerMove(e.localPosition),
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (_cursorPos != null || _sparks.isNotEmpty)
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _CursorAuraPainter(
                      cursorPos: _cursorPos,
                      sparks: _sparks,
                      nowMs: DateTime.now().millisecondsSinceEpoch,
                      primary: widget.primaryColor,
                      secondary: widget.secondaryColor,
                      isDark: widget.isDark,
                      vivid: widget.effectLevel == AmbientEffectLevel.vivid,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CursorAuraPainter extends CustomPainter {
  const _CursorAuraPainter({
    required this.cursorPos,
    required this.sparks,
    required this.nowMs,
    required this.primary,
    required this.secondary,
    required this.isDark,
    required this.vivid,
  });

  final Offset? cursorPos;
  final List<_CursorSpark> sparks;
  final int nowMs;
  final Color primary;
  final Color secondary;
  final bool isDark;
  final bool vivid;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. 柔和环境追光柔晕
    final c = cursorPos;
    if (c != null) {
      final auraR = vivid ? 240.0 : 195.0;
      final auraAlpha = isDark ? (vivid ? 0.13 : 0.09) : (vivid ? 0.10 : 0.07);
      final auraPaint = Paint()
        ..shader = RadialGradient(
          colors: [
            primary.withOpacityCompat(auraAlpha),
            secondary.withOpacityCompat(auraAlpha * 0.42),
            Colors.transparent,
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(Rect.fromCircle(center: c, radius: auraR));
      canvas.drawCircle(c, auraR, auraPaint);
    }

    // 2. 四芒星尘微粒拖尾
    for (final s in sparks) {
      final age = (nowMs - s.bornMs) / s.lifeMs;
      if (age < 0 || age >= 1.0) continue;
      final dt = (nowMs - s.bornMs) / 1000.0;
      final pos = Offset(s.x + s.vx * dt, s.y + s.vy * dt);
      final fade = (1.0 - Curves.easeInQuad.transform(age)).clamp(0.0, 1.0);
      final col = (s.useSecondary ? secondary : primary)
          .withOpacityCompat((0.82 * fade).clamp(0.0, 1.0));
      final r = s.radius * (0.55 + 0.45 * fade);
      if (s.isStar) {
        _drawFourPointStar(canvas, pos, r * 1.45, col);
      } else {
        canvas.drawCircle(
          pos,
          r,
          Paint()
            ..color = col
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.4),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CursorAuraPainter oldDelegate) => true;
}

/// 桌面端专属：全息 3D 透视倾斜 + 镜面镭射扫光收藏卡片包装器
/// - 鼠标在卡片上移动时按真实 3D 透视矩阵丝滑倾斜（±4.8° 克制黄金倾角）
/// - 表面实时投射跟随指针坐标的镜面反光斑 + 棱镜斜向扫光，质感媲美实体二次元 SSR 闪卡
class DesktopHoloTiltCard extends StatefulWidget {
  const DesktopHoloTiltCard({
    super.key,
    required this.child,
    required this.accentColor,
    this.secondaryColor,
    this.borderRadius = const BorderRadius.all(Radius.circular(22)),
    this.maxTiltDeg = 4.6,
    this.hoverElevationY = -5.0,
    this.enabled = true,
    this.onHoverChanged,
  });

  final Widget child;
  final Color accentColor;
  final Color? secondaryColor;
  final BorderRadius borderRadius;
  final double maxTiltDeg;
  final double hoverElevationY;
  final bool enabled;
  final ValueChanged<bool>? onHoverChanged;

  @override
  State<DesktopHoloTiltCard> createState() => _DesktopHoloTiltCardState();
}

class _DesktopHoloTiltCardState extends State<DesktopHoloTiltCard> {
  bool _hovered = false;
  Offset _norm = Offset.zero; // -1..1

  void _updateHover(PointerEvent event, Size size) {
    if (!widget.enabled || size.width <= 0 || size.height <= 0) return;
    final nx = ((event.localPosition.dx / size.width) - 0.5) * 2.0;
    final ny = ((event.localPosition.dy / size.height) - 0.5) * 2.0;
    final clamped = Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0));
    if ((clamped - _norm).distance > 0.035) {
      setState(() => _norm = clamped);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || _isInWidgetTest()) {
      return MouseRegion(
        onEnter: (_) => widget.onHoverChanged?.call(true),
        onExit: (_) => widget.onHoverChanged?.call(false),
        child: widget.child,
      );
    }

    final maxRad = widget.maxTiltDeg * math.pi / 180.0;
    final tiltX = _hovered ? (-_norm.dy * maxRad) : 0.0;
    final tiltY = _hovered ? (_norm.dx * maxRad) : 0.0;
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, 0.0012)
      ..translateByDouble(
        0.0,
        _hovered ? widget.hoverElevationY : 0.0,
        0.0,
        1.0,
      )
      ..rotateX(tiltX)
      ..rotateY(tiltY);

    final sec = widget.secondaryColor ??
        Color.lerp(widget.accentColor, Colors.white, 0.45)!;

    return LayoutBuilder(
      builder: (context, constraints) {
        final cardSize = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 260,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 340,
        );
        return MouseRegion(
          onEnter: (e) {
            setState(() => _hovered = true);
            _updateHover(e, cardSize);
            widget.onHoverChanged?.call(true);
          },
          onHover: (e) => _updateHover(e, cardSize),
          onExit: (_) {
            setState(() {
              _hovered = false;
              _norm = Offset.zero;
            });
            widget.onHoverChanged?.call(false);
          },
          child: AnimatedContainer(
            duration: Duration(milliseconds: _hovered ? 110 : 280),
            curve: Curves.easeOutCubic,
            transform: matrix,
            transformAlignment: Alignment.center,
            child: ClipRRect(
              borderRadius: widget.borderRadius,
              child: Stack(
                fit: StackFit.passthrough,
                children: [
                  widget.child,
                  // 镜面动态高光斑 + 全息棱镜斜向扫光（仅悬停时渐显）
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 220),
                        opacity: _hovered ? 1.0 : 0.0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: widget.borderRadius,
                            gradient: RadialGradient(
                              center: Alignment(_norm.dx * 0.85, _norm.dy * 0.85),
                              radius: 0.92,
                              colors: [
                                Colors.white.withOpacityCompat(0.20),
                                sec.withOpacityCompat(0.08),
                                Colors.transparent,
                              ],
                              stops: const [0.0, 0.36, 1.0],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 240),
                        opacity: _hovered ? 0.85 : 0.0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: widget.borderRadius,
                            gradient: LinearGradient(
                              begin: Alignment(-1.2 + _norm.dx * 0.6, -1.0),
                              end: Alignment(1.2 + _norm.dx * 0.6, 1.0),
                              stops: const [0.35, 0.49, 0.53, 0.68],
                              colors: [
                                Colors.transparent,
                                Colors.white.withOpacityCompat(0.14),
                                widget.accentColor.withOpacityCompat(0.12),
                                Colors.transparent,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 桌面端专属：VisionOS 级棱镜玻璃高光框 + 可选极光流光脉冲描边
/// - 常态呈现顶部 1px 晶莹玻璃折射高光线
/// - [activeGlow] 为 true 时驱动环绕圆角缓慢流转的主题双色星轨流光边（如 AI 回复中或角色聚光台）
class DesktopPrismaticRim extends StatefulWidget {
  const DesktopPrismaticRim({
    super.key,
    required this.child,
    required this.primaryColor,
    required this.secondaryColor,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.activeGlow = false,
    this.showTopSpecular = true,
  });

  final Widget child;
  final Color primaryColor;
  final Color secondaryColor;
  final BorderRadius borderRadius;
  final bool activeGlow;
  final bool showTopSpecular;

  @override
  State<DesktopPrismaticRim> createState() => _DesktopPrismaticRimState();
}

class _DesktopPrismaticRimState extends State<DesktopPrismaticRim>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _reduceMotion = false;

  bool get _shouldAnimate =>
      widget.activeGlow &&
      !desktopResizingNotifier.value &&
      !_reduceMotion &&
      !_isInWidgetTest();

  void _syncAnimationState() {
    if (mounted) {
      _reduceMotion = TavernMotionPolicy.reduceMotion(context);
    }
    if (_shouldAnimate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!_shouldAnimate && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 5600),
      value: 0.2,
    );
    desktopResizingNotifier.addListener(_syncAnimationState);
    TavernMotionPolicy.userReduceMotion.addListener(_syncAnimationState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant DesktopPrismaticRim oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimationState();
  }

  @override
  void dispose() {
    desktopResizingNotifier.removeListener(_syncAnimationState);
    TavernMotionPolicy.userReduceMotion.removeListener(_syncAnimationState);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (widget.showTopSpecular)
          Positioned(
            top: 0,
            left: 18,
            right: 18,
            height: 1.2,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      Colors.white.withOpacityCompat(0.55),
                      widget.secondaryColor.withOpacityCompat(0.45),
                      Colors.white.withOpacityCompat(0.45),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (widget.activeGlow)
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _controller,
                  builder: (context, _) => CustomPaint(
                    painter: _PrismaticBorderPainter(
                      phase: _controller.value * math.pi * 2.0,
                      radius: widget.borderRadius.topLeft.x,
                      primary: widget.primaryColor,
                      secondary: widget.secondaryColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _PrismaticBorderPainter extends CustomPainter {
  const _PrismaticBorderPainter({
    required this.phase,
    required this.radius,
    required this.primary,
    required this.secondary,
  });

  final double phase;
  final double radius;
  final Color primary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(0.9),
      Radius.circular(radius),
    );
    final shader = SweepGradient(
      center: Alignment.center,
      startAngle: 0,
      endAngle: math.pi * 2.0,
      transform: GradientRotation(phase),
      colors: [
        primary.withOpacityCompat(0.0),
        primary.withOpacityCompat(0.75),
        Colors.white.withOpacityCompat(0.85),
        secondary.withOpacityCompat(0.72),
        primary.withOpacityCompat(0.0),
        secondary.withOpacityCompat(0.32),
        primary.withOpacityCompat(0.0),
      ],
      stops: const [0.0, 0.14, 0.22, 0.30, 0.44, 0.72, 1.0],
    ).createShader(rect);

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.85
      ..shader = shader;
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _PrismaticBorderPainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.primary != primary ||
      oldDelegate.secondary != secondary;
}

/// 桌面宽屏专属：极轻呼吸极光背景环境光云（赋予大屏壁纸电影纵深与流动空气感）
class DesktopCinemaAmbientAurora extends StatefulWidget {
  const DesktopCinemaAmbientAurora({
    super.key,
    required this.primaryColor,
    required this.secondaryColor,
    required this.isDark,
    required this.effectLevel,
  });

  final Color primaryColor;
  final Color secondaryColor;
  final bool isDark;
  final AmbientEffectLevel effectLevel;

  @override
  State<DesktopCinemaAmbientAurora> createState() =>
      _DesktopCinemaAmbientAuroraState();
}

class _DesktopCinemaAmbientAuroraState extends State<DesktopCinemaAmbientAurora>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _reduceMotion = false;

  bool get _shouldAnimate =>
      !_isInWidgetTest() &&
      !desktopResizingNotifier.value &&
      !_reduceMotion &&
      widget.effectLevel != AmbientEffectLevel.minimal;

  void _syncAnimationState() {
    if (mounted) {
      _reduceMotion = TavernMotionPolicy.reduceMotion(context);
    }
    if (_shouldAnimate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!_shouldAnimate && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
      value: 0.35,
    );
    desktopResizingNotifier.addListener(_syncAnimationState);
    TavernMotionPolicy.userReduceMotion.addListener(_syncAnimationState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant DesktopCinemaAmbientAurora oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimationState();
  }

  @override
  void dispose() {
    desktopResizingNotifier.removeListener(_syncAnimationState);
    TavernMotionPolicy.userReduceMotion.removeListener(_syncAnimationState);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.effectLevel == AmbientEffectLevel.minimal) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final p = _controller.value * math.pi * 2.0;
            final alpha = widget.isDark
                ? (widget.effectLevel == AmbientEffectLevel.vivid ? 0.16 : 0.10)
                : (widget.effectLevel == AmbientEffectLevel.vivid
                    ? 0.13
                    : 0.08);
            return Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(
                        -0.72 + math.sin(p) * 0.18,
                        -0.68 + math.cos(p * 0.8) * 0.14,
                      ),
                      radius: 0.95,
                      colors: [
                        widget.primaryColor.withOpacityCompat(alpha),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(
                        0.76 + math.cos(p * 0.9) * 0.16,
                        0.64 + math.sin(p * 1.1) * 0.15,
                      ),
                      radius: 1.05,
                      colors: [
                        widget.secondaryColor.withOpacityCompat(alpha * 0.9),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 高定主题双色微光宝石色卡芯片（替代平淡灰白 ChoiceChip，支持悬停微浮发光与动态主题星芒标识）
class DesktopThemePaletteChip extends StatefulWidget {
  const DesktopThemePaletteChip({
    super.key,
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final TavernThemePreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<DesktopThemePaletteChip> createState() =>
      _DesktopThemePaletteChipState();
}

class _DesktopThemePaletteChipState extends State<DesktopThemePaletteChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final currentTokens = context.tavernTokens;
    final pTokens = tokensForPreset(widget.preset);
    final isDynamic =
        PortraitMediaTypeExt.inferFromUrl(widget.preset.bannerAsset).isDynamic;
    final active = widget.selected || _hovered;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, _hovered ? -1.8 : 0.0, 0.0, 1.0),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
          decoration: BoxDecoration(
            gradient: widget.selected
                ? LinearGradient(
                    colors: [
                      pTokens.accent.withOpacityCompat(
                        currentTokens.isDark ? 0.36 : 0.24,
                      ),
                      pTokens.secondaryAccent.withOpacityCompat(
                        currentTokens.isDark ? 0.24 : 0.16,
                      ),
                    ],
                  )
                : null,
            color: widget.selected
                ? null
                : currentTokens.surfaceGlass.withOpacityCompat(
                    _hovered ? 0.92 : 0.72,
                  ),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: widget.selected
                  ? pTokens.accent
                  : (_hovered
                      ? pTokens.accent.withOpacityCompat(0.65)
                      : currentTokens.glassBorder),
              width: widget.selected ? 1.45 : 0.95,
            ),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: pTokens.accent.withOpacityCompat(
                        widget.selected ? 0.28 : 0.16,
                      ),
                      blurRadius: widget.selected ? 12 : 8,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 主题专属双色渐变微光宝石点
              Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [pTokens.accent, pTokens.secondaryAccent],
                  ),
                  border: Border.all(
                    color: pTokens.isDark
                        ? Colors.white.withOpacityCompat(0.65)
                        : Colors.white,
                    width: 1.0,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: pTokens.accent.withOpacityCompat(0.55),
                      blurRadius: 5,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(
                widget.preset.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight:
                      widget.selected ? FontWeight.w800 : FontWeight.w600,
                  color: widget.selected
                      ? currentTokens.primaryText
                      : currentTokens.secondaryText,
                ),
              ),
              if (isDynamic) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 11.5,
                  color: pTokens.accent,
                ),
              ],
              if (widget.selected) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.check_rounded,
                  size: 12.5,
                  color: pTokens.accent,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面端高定「风格工坊 · 实景悬停预演画廊弹窗」
/// - 鼠标悬停右侧缩略图卡片，左侧高清舞台即刻溶图预演壁纸、配色三色珠、高定编号与粒子徽标（手机 App 无法实现的电脑专属悬停试穿体验）
/// - 点击任意卡片即刻落地换装，并触发全屏星穹棱镜光波转场
Future<void> showDesktopThemePaletteDialog(
  BuildContext context, {
  required TavernThemePreset currentPreset,
  required ValueChanged<TavernThemePreset> onSelectPreset,
  required AmbientEffectLevel currentEffectLevel,
  required ValueChanged<AmbientEffectLevel> onSelectEffectLevel,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭风格工坊',
    barrierColor: Colors.black.withOpacityCompat(0.52),
    transitionDuration: const Duration(milliseconds: 240),
    pageBuilder: (ctx, _, __) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Material(
            color: Colors.transparent,
            child: _DesktopThemePaletteDialogBody(
              initialPreset: currentPreset,
              onSelectPreset: onSelectPreset,
              initialEffectLevel: currentEffectLevel,
              onSelectEffectLevel: onSelectEffectLevel,
            ),
          ),
        ),
      );
    },
    transitionBuilder: (_, anim, __, child) {
      final curved = Curves.easeOutBack.transform(anim.value);
      return FadeTransition(
        opacity: anim,
        child: Transform.scale(
          scale: 0.94 + 0.06 * curved,
          child: child,
        ),
      );
    },
  );
}

enum _WorkshopFilter { all, dynamicStage, scenery, light, dark }

extension _WorkshopFilterX on _WorkshopFilter {
  String get label => switch (this) {
        _WorkshopFilter.all => '全部装扮',
        _WorkshopFilter.dynamicStage => '动态剧场',
        _WorkshopFilter.scenery => '高清场景',
        _WorkshopFilter.light => '日间轻柔',
        _WorkshopFilter.dark => '深夜氛围',
      };
}

class _DesktopThemePaletteDialogBody extends StatefulWidget {
  const _DesktopThemePaletteDialogBody({
    required this.initialPreset,
    required this.onSelectPreset,
    required this.initialEffectLevel,
    required this.onSelectEffectLevel,
  });

  final TavernThemePreset initialPreset;
  final ValueChanged<TavernThemePreset> onSelectPreset;
  final AmbientEffectLevel initialEffectLevel;
  final ValueChanged<AmbientEffectLevel> onSelectEffectLevel;

  @override
  State<_DesktopThemePaletteDialogBody> createState() =>
      _DesktopThemePaletteDialogBodyState();
}

class _DesktopThemePaletteDialogBodyState
    extends State<_DesktopThemePaletteDialogBody> {
  late TavernThemePreset _selected;
  TavernThemePreset? _hoveredPreset;
  late AmbientEffectLevel _level;
  _WorkshopFilter _filter = _WorkshopFilter.all;

  @override
  void initState() {
    super.initState();
    _selected = widget.initialPreset;
    _level = widget.initialEffectLevel;
  }

  List<TavernThemePreset> _filteredPresets() {
    return TavernThemePreset.values.where((preset) {
      final t = tokensForPreset(preset);
      final isDynamic =
          PortraitMediaTypeExt.inferFromUrl(preset.bannerAsset).isDynamic ||
              PortraitMediaTypeExt.inferFromUrl(preset.wallpaperAsset)
                  .isDynamic;
      return switch (_filter) {
        _WorkshopFilter.all => true,
        _WorkshopFilter.dynamicStage => isDynamic,
        _WorkshopFilter.scenery => !isDynamic && t.hasHomeHeroBanner,
        _WorkshopFilter.light => !t.isDark,
        _WorkshopFilter.dark => t.isDark,
      };
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final previewPreset = _hoveredPreset ?? _selected;
    final previewTokens = tokensForPreset(previewPreset);
    final selectedTokens = tokensForPreset(_selected);
    final filtered = _filteredPresets();
    final screenW = MediaQuery.sizeOf(context).width;
    final showSplitPreview = screenW >= 820;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: showSplitPreview ? 940 : 640,
        maxHeight: 610,
      ),
      child: DesktopPrismaticRim(
        primaryColor: previewTokens.accent,
        secondaryColor: previewTokens.secondaryAccent,
        activeGlow: true,
        borderRadius: BorderRadius.circular(28),
        child: GlassSurface(
          blur: 24,
          color: selectedTokens.surfaceElevated.withOpacityCompat(0.94),
          borderColor: previewTokens.accent.withOpacityCompat(0.45),
          borderRadius: BorderRadius.circular(28),
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. 顶部标题与粒子档位快切
              Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 240),
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          previewTokens.accent,
                          previewTokens.secondaryAccent,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: previewTokens.accent.withOpacityCompat(0.42),
                          blurRadius: 12,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.palette_rounded,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '桌面端高定风格工坊',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: selectedTokens.primaryText,
                            letterSpacing: 0.3,
                          ),
                        ),
                        Text(
                          _hoveredPreset != null && _hoveredPreset != _selected
                              ? '鼠标悬停预演：${_hoveredPreset!.fullTitle} · 点击即刻触发星穹光波换装'
                              : '悬停卡片实时预演 · 当前装扮：${_selected.fullTitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.6,
                            color: selectedTokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 粒子氛围档位快切
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: selectedTokens.surfaceGlass,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: selectedTokens.glassBorder),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: AmbientEffectLevel.values.map((lv) {
                        final on = lv == _level;
                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () {
                              setState(() => _level = lv);
                              widget.onSelectEffectLevel(lv);
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9.5,
                                vertical: 4.5,
                              ),
                              decoration: BoxDecoration(
                                color: on
                                    ? previewTokens.accent
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                lv.label,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w700,
                                  color: on
                                      ? Colors.white
                                      : selectedTokens.secondaryText,
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: '关闭',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(
                      Icons.close_rounded,
                      color: selectedTokens.secondaryText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 2. 分类过滤条
              SizedBox(
                height: 30,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _WorkshopFilter.values.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, idx) {
                    final f = _WorkshopFilter.values[idx];
                    final on = f == _filter;
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => setState(() => _filter = f),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: on
                                ? previewTokens.accent.withOpacityCompat(0.18)
                                : selectedTokens.surfaceGlass,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: on
                                  ? previewTokens.accent
                                  : selectedTokens.glassBorder,
                            ),
                          ),
                          child: Text(
                            f == _WorkshopFilter.all
                                ? '${f.label} (${TavernThemePreset.values.length})'
                                : f.label,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight:
                                  on ? FontWeight.w800 : FontWeight.w600,
                              color: on
                                  ? selectedTokens.primaryText
                                  : selectedTokens.secondaryText,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),

              // 3. 主体：左翼实时悬停大预览舞台 + 右翼缩略图画廊网格
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showSplitPreview) ...[
                      SizedBox(
                        width: 296,
                        child: _WorkshopLivePreviewStage(
                          key: const Key('desktop_workshop_live_preview'),
                          preset: previewPreset,
                          isEquipped: previewPreset == _selected,
                          onEquip: () {
                            setState(() => _selected = previewPreset);
                            widget.onSelectPreset(previewPreset);
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                    ],
                    Expanded(
                      child: GridView.builder(
                        physics: const BouncingScrollPhysics(),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: showSplitPreview ? 3 : 3,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: 1.44,
                        ),
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final preset = filtered[index];
                          return _WorkshopThemePreviewTile(
                            preset: preset,
                            selected: preset == _selected,
                            previewed: preset == _hoveredPreset,
                            onHoverChanged: (hovering) {
                              if (hovering && _hoveredPreset != preset) {
                                setState(() => _hoveredPreset = preset);
                              } else if (!hovering &&
                                  _hoveredPreset == preset) {
                                setState(() => _hoveredPreset = null);
                              }
                            },
                            onTap: () {
                              setState(() => _selected = preset);
                              widget.onSelectPreset(preset);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 风格工坊左翼：鼠标悬停实时预演舞台（溶图切换壁纸 + 三色色卡珠 + 高定编号 + 一键应用）
class _WorkshopLivePreviewStage extends StatelessWidget {
  const _WorkshopLivePreviewStage({
    super.key,
    required this.preset,
    required this.isEquipped,
    required this.onEquip,
  });

  final TavernThemePreset preset;
  final bool isEquipped;
  final VoidCallback onEquip;

  @override
  Widget build(BuildContext context) {
    final pTokens = tokensForPreset(preset);
    final mediaType = PortraitMediaTypeExt.inferFromUrl(preset.bannerAsset);
    final isDynamic = mediaType.isDynamic;
    final isVideo = mediaType == PortraitMediaType.video;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: pTokens.accent.withOpacityCompat(0.55),
          width: 1.3,
        ),
        boxShadow: [
          BoxShadow(
            color: pTokens.accent.withOpacityCompat(0.24),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 360),
            switchInCurve: Curves.easeOutCubic,
            child: SizedBox.expand(
              key: ValueKey('workshop_stage_${preset.name}'),
              child: TavernPortraitImage(
                source: preset.wallpaperAssetFor(isWide: true),
                enableVideo: false,
                enableAnimation: false,
                enableLive2d: false,
                maxDecodeWidth: 1280,
                alignment: preset.wallpaperAlignment,
                fallbackColors: [pTokens.accent, pTokens.secondaryAccent],
              ),
            ),
          ),
          // 底部暗角保护信息可读性
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.38, 1.0],
                  colors: [
                    Colors.black.withOpacityCompat(0.32),
                    Colors.transparent,
                    Colors.black.withOpacityCompat(0.90),
                  ],
                ),
              ),
            ),
          ),
          // 顶部编号与动态介质徽标
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacityCompat(0.52),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withOpacityCompat(0.22),
                    ),
                  ),
                  child: Text(
                    preset.serialCode,
                    style: const TextStyle(
                      fontSize: 11.6,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
                const Spacer(),
                if (isDynamic)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [pTokens.accent, pTokens.secondaryAccent],
                      ),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      isVideo ? '动态 MP4' : '动态 WebP',
                      style: const TextStyle(
                        fontSize: 11.0,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // 底部主题档案与一键穿戴
          Positioned(
            left: 14,
            right: 14,
            bottom: 14,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    for (final c in [
                      pTokens.accent,
                      pTokens.secondaryAccent,
                      pTokens.scaffoldBg,
                    ]) ...[
                      Container(
                        width: 13,
                        height: 13,
                        margin: const EdgeInsets.only(right: 5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: c,
                          border: Border.all(
                            color: Colors.white.withOpacityCompat(0.85),
                            width: 1.2,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        preset.effectBadgeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.6,
                          fontWeight: FontWeight.w700,
                          color: Colors.white.withOpacityCompat(0.90),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  preset.fullTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  preset.subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.2,
                    height: 1.4,
                    color: Colors.white.withOpacityCompat(0.82),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: isEquipped
                          ? Colors.white.withOpacityCompat(0.18)
                          : pTokens.accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    onPressed: onEquip,
                    icon: Icon(
                      isEquipped
                          ? Icons.check_circle_rounded
                          : Icons.auto_awesome_rounded,
                      size: 16,
                    ),
                    label: Text(
                      isEquipped ? '当前已装扮' : '立即应用此风格',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 风格工坊右翼：高清微缩实景卡片（带 Hover 实时预演通知 + 动态闪标 + 选中星环框）
class _WorkshopThemePreviewTile extends StatefulWidget {
  const _WorkshopThemePreviewTile({
    required this.preset,
    required this.selected,
    required this.previewed,
    required this.onHoverChanged,
    required this.onTap,
  });

  final TavernThemePreset preset;
  final bool selected;
  final bool previewed;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onTap;

  @override
  State<_WorkshopThemePreviewTile> createState() =>
      _WorkshopThemePreviewTileState();
}

class _WorkshopThemePreviewTileState extends State<_WorkshopThemePreviewTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pTokens = tokensForPreset(widget.preset);
    final mediaType =
        PortraitMediaTypeExt.inferFromUrl(widget.preset.bannerAsset);
    final isDynamic = mediaType.isDynamic;
    final isVideo = mediaType == PortraitMediaType.video;
    final highlighted = widget.selected || _hovered || widget.previewed;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        widget.onHoverChanged(true);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onHoverChanged(false);
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, _hovered ? -3.0 : 0.0, 0.0, 1.0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: widget.selected
                  ? pTokens.accent
                  : (_hovered
                      ? pTokens.accent.withOpacityCompat(0.78)
                      : Colors.white.withOpacityCompat(0.18)),
              width: widget.selected ? 2.0 : 1.1,
            ),
            boxShadow: highlighted
                ? [
                    BoxShadow(
                      color: pTokens.accent.withOpacityCompat(
                        widget.selected ? 0.34 : 0.22,
                      ),
                      blurRadius: widget.selected ? 16 : 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 主题缩略壁纸
              AnimatedScale(
                duration: const Duration(milliseconds: 220),
                scale: _hovered ? 1.06 : 1.0,
                child: TavernPortraitImage(
                  source: widget.preset.wallpaperAssetFor(isWide: true),
                  enableVideo: false,
                  enableAnimation: false,
                  enableLive2d: false,
                  maxDecodeWidth: 360,
                  alignment: widget.preset.wallpaperAlignment,
                  fallbackColors: [pTokens.accent, pTokens.secondaryAccent],
                ),
              ),
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.45, 1.0],
                      colors: [
                        Colors.black.withOpacityCompat(0.18),
                        Colors.transparent,
                        Colors.black.withOpacityCompat(0.84),
                      ],
                    ),
                  ),
                ),
              ),
              // 左上角动态介质标
              if (isDynamic)
                Positioned(
                  top: 7,
                  left: 7,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [pTokens.accent, pTokens.secondaryAccent],
                      ),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      isVideo ? 'MP4' : '动态',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              // 右上角已穿戴勾标
              if (widget.selected)
                Positioned(
                  top: 6,
                  right: 6,
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: pTokens.accent,
                      boxShadow: [
                        BoxShadow(
                          color: pTokens.accent.withOpacityCompat(0.65),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      size: 13,
                      color: Colors.white,
                    ),
                  ),
                ),
              // 底部主题色珠 + 名称
              Positioned(
                left: 8,
                right: 8,
                bottom: 7,
                child: Row(
                  children: [
                    Container(
                      width: 9.5,
                      height: 9.5,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [pTokens.accent, pTokens.secondaryAccent],
                        ),
                        border: Border.all(
                          color: Colors.white.withOpacityCompat(0.9),
                          width: 1.0,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5.5),
                    Expanded(
                      child: Text(
                        widget.preset.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          shadows: [
                            Shadow(blurRadius: 6, color: Color(0xCC000000)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面端专属：可拖拽发光分栏调节手柄（供聊天室实时拉宽/拉窄左翼动态立绘舞台，双击复位黄金比例）
class DesktopResizableSplitHandle extends StatefulWidget {
  const DesktopResizableSplitHandle({
    super.key,
    required this.accentColor,
    required this.secondaryColor,
    required this.onDragDelta,
    required this.onDoubleTapReset,
    this.tooltip = '左右拖动调节立绘舞台宽度（双击恢复默认比例）',
    this.onDragStart,
    this.onDragEnd,
  });

  final Color accentColor;
  final Color secondaryColor;
  final ValueChanged<double> onDragDelta;
  final VoidCallback onDoubleTapReset;
  final String tooltip;
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;

  @override
  State<DesktopResizableSplitHandle> createState() =>
      _DesktopResizableSplitHandleState();
}

class _DesktopResizableSplitHandleState
    extends State<DesktopResizableSplitHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  void dispose() {
    if (_dragging) {
      _dragging = false;
      final onEnd = widget.onDragEnd;
      if (onEnd != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => onEnd());
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: widget.onDoubleTapReset,
          onHorizontalDragStart: (_) {
            setState(() => _dragging = true);
            widget.onDragStart?.call();
          },
          onHorizontalDragUpdate: (d) => widget.onDragDelta(d.delta.dx),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            widget.onDragEnd?.call();
          },
          onHorizontalDragCancel: () {
            setState(() => _dragging = false);
            widget.onDragEnd?.call();
          },
          child: SizedBox(
            width: 14,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                width: active ? 4.4 : 2.2,
                height: active ? 76 : 42,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  gradient: active
                      ? LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            widget.accentColor,
                            widget.secondaryColor,
                          ],
                        )
                      : null,
                  color: active
                      ? null
                      : Colors.white.withOpacityCompat(0.22),
                  boxShadow: active
                      ? [
                          BoxShadow(
                            color: widget.accentColor.withOpacityCompat(0.55),
                            blurRadius: 12,
                          ),
                        ]
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void _drawFourPointStar(Canvas canvas, Offset center, double r, Color color) {
  final path = Path()
    ..moveTo(center.dx, center.dy - r)
    ..quadraticBezierTo(center.dx, center.dy, center.dx + r, center.dy)
    ..quadraticBezierTo(center.dx, center.dy, center.dx, center.dy + r)
    ..quadraticBezierTo(center.dx, center.dy, center.dx - r, center.dy)
    ..quadraticBezierTo(center.dx, center.dy, center.dx, center.dy - r)
    ..close();
  canvas.drawPath(path, Paint()..color = color);
}

/// 桌面与移动端全适配的横向画廊容器（用于立绘选择、背景选择、世界书封面选择）
/// - 电脑端支持 3 重丝滑横滑：鼠标滚轮直接横向滚动（无需按 Shift）+ 鼠标左键按住拖拽 + 左右悬浮琉璃翻页箭头按钮
/// - 底部自带极简滚动进度细条，直观提示后方还有更多立绘/壁纸可选
class TavernHorizontalGallery extends StatefulWidget {
  const TavernHorizontalGallery({
    super.key,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.separatorWidth = 9.0,
    this.scrollStep = 260.0,
    this.padding,
  });

  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double separatorWidth;
  final double scrollStep;
  final EdgeInsetsGeometry? padding;

  @override
  State<TavernHorizontalGallery> createState() =>
      _TavernHorizontalGalleryState();
}

class _TavernHorizontalGalleryState extends State<TavernHorizontalGallery> {
  final ScrollController _scrollCtrl = ScrollController();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;
  double _scrollRatio = 0.0;
  double _viewportRatio = 1.0;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_syncScrollMetrics);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncScrollMetrics());
  }

  @override
  void didUpdateWidget(covariant TavernHorizontalGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemCount != widget.itemCount) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncScrollMetrics());
    }
  }

  void _syncScrollMetrics() {
    if (!mounted || !_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final max = pos.maxScrollExtent;
    final left = pos.pixels > 2.0;
    final right = max > 2.0 && pos.pixels < max - 2.0;
    final ratio = max > 0 ? (pos.pixels / max).clamp(0.0, 1.0) : 0.0;
    final total = pos.viewportDimension + max;
    final vpRatio =
        total > 0 ? (pos.viewportDimension / total).clamp(0.14, 1.0) : 1.0;
    if (left != _canScrollLeft ||
        right != _canScrollRight ||
        (ratio - _scrollRatio).abs() > 0.015 ||
        (vpRatio - _viewportRatio).abs() > 0.015) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
        _scrollRatio = ratio;
        _viewportRatio = vpRatio;
      });
    }
  }

  void _scrollBy(double delta) {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    if ((target - pos.pixels).abs() < 0.5) return;
    _scrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.maxScrollExtent <= 0) return;
    // 支持鼠标垂直滚轮直接驱动横向滚动（也兼容触控板水平滑动），并通过 Resolver 接管避免误触发外层竖向弹窗滚动
    final rawDelta = event.scrollDelta.dx.abs() > event.scrollDelta.dy.abs()
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (rawDelta == 0) return;
    final next = (pos.pixels + rawDelta).clamp(0.0, pos.maxScrollExtent);
    if ((next - pos.pixels).abs() >= 0.5) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        if (_scrollCtrl.hasClients) {
          final clamped = (_scrollCtrl.position.pixels + rawDelta)
              .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
          _scrollCtrl.jumpTo(clamped);
        }
      });
    }
  }

  void _scrubToTrackX(double localDx, double trackW) {
    if (!_scrollCtrl.hasClients || trackW <= 0) return;
    final max = _scrollCtrl.position.maxScrollExtent;
    if (max <= 0) return;
    final ratio = (localDx / trackW).clamp(0.0, 1.0);
    _scrollCtrl.jumpTo(max * ratio);
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_syncScrollMetrics);
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final hasOverflow = _canScrollLeft || _canScrollRight;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: widget.height,
          child: MouseRegion(
            cursor: hasOverflow
                ? SystemMouseCursors.grab
                : SystemMouseCursors.basic,
            child: Listener(
              onPointerSignal: _handlePointerSignal,
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  _syncScrollMetrics();
                  return false;
                },
                child: Stack(
                  children: [
                    ScrollConfiguration(
                      behavior: const TavernScrollBehavior(),
                      child: ListView.separated(
                        controller: _scrollCtrl,
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        padding: widget.padding,
                        itemCount: widget.itemCount,
                        separatorBuilder: (_, __) =>
                            SizedBox(width: widget.separatorWidth),
                        itemBuilder: widget.itemBuilder,
                      ),
                    ),
                    // 左侧柔和羽化（透传指针，不影响边缘拖拽）与悬浮翻页箭头
                    if (_canScrollLeft) ...[
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: 34,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: [
                                  tokens.surfaceElevated
                                      .withOpacityCompat(0.88),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 2,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: _GalleryArrowButton(
                            isNext: false,
                            accent: tokens.accent,
                            onTap: () => _scrollBy(-widget.scrollStep),
                          ),
                        ),
                      ),
                    ],
                    // 右侧柔和羽化（透传指针，不影响边缘拖拽）与悬浮翻页箭头
                    if (_canScrollRight) ...[
                      Positioned(
                        right: 0,
                        top: 0,
                        bottom: 0,
                        width: 36,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerRight,
                                end: Alignment.centerLeft,
                                colors: [
                                  tokens.surfaceElevated
                                      .withOpacityCompat(0.88),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 2,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: _GalleryArrowButton(
                            isNext: true,
                            accent: tokens.accent,
                            onTap: () => _scrollBy(widget.scrollStep),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        // 有剩余项目时在底部呈现可点击/拖拽的极简滚动滑槽，提醒并可视化当前浏览进度
        if (hasOverflow) ...[
          const SizedBox(height: 2),
          LayoutBuilder(
            builder: (context, constraints) {
              final trackW = constraints.maxWidth;
              final thumbW = (trackW * _viewportRatio).clamp(28.0, trackW);
              final left = (trackW - thumbW) * _scrollRatio;
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => _scrubToTrackX(d.localPosition.dx, trackW),
                  onHorizontalDragUpdate: (d) =>
                      _scrubToTrackX(d.localPosition.dx, trackW),
                  child: SizedBox(
                    height: 12,
                    width: trackW,
                    child: Center(
                      child: Container(
                        height: 4,
                        width: trackW,
                        decoration: BoxDecoration(
                          color: tokens.glassBorder.withOpacityCompat(0.55),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Stack(
                          children: [
                            Positioned(
                              left: left,
                              top: 0,
                              bottom: 0,
                              width: thumbW,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      tokens.accent,
                                      tokens.secondaryAccent,
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _GalleryArrowButton extends StatefulWidget {
  const _GalleryArrowButton({
    required this.isNext,
    required this.accent,
    required this.onTap,
  });

  final bool isNext;
  final Color accent;
  final VoidCallback onTap;

  @override
  State<_GalleryArrowButton> createState() => _GalleryArrowButtonState();
}

class _GalleryArrowButtonState extends State<_GalleryArrowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.isNext ? '向右查看更多（也可鼠标拖拽或滚轮滚动）' : '向左返回查看',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 26,
            height: 26,
            margin: EdgeInsets.only(
              left: widget.isNext ? 0 : 2,
              right: widget.isNext ? 2 : 0,
            ),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovered
                  ? widget.accent
                  : Colors.black.withOpacityCompat(0.62),
              border: Border.all(
                color: Colors.white.withOpacityCompat(_hovered ? 0.85 : 0.35),
                width: 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacityCompat(0.28),
                  blurRadius: 8,
                ),
              ],
            ),
            alignment: Alignment.center,
            child: CustomPaint(
              size: const Size(10, 10),
              painter: _ChevronArrowPainter(
                pointingRight: widget.isNext,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChevronArrowPainter extends CustomPainter {
  const _ChevronArrowPainter({
    required this.pointingRight,
    required this.color,
  });

  final bool pointingRight;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    if (pointingRight) {
      path
        ..moveTo(size.width * 0.34, size.height * 0.16)
        ..lineTo(size.width * 0.72, size.height * 0.5)
        ..lineTo(size.width * 0.34, size.height * 0.84);
    } else {
      path
        ..moveTo(size.width * 0.66, size.height * 0.16)
        ..lineTo(size.width * 0.28, size.height * 0.5)
        ..lineTo(size.width * 0.66, size.height * 0.84);
    }
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(covariant _ChevronArrowPainter oldDelegate) =>
      oldDelegate.pointingRight != pointingRight || oldDelegate.color != color;
}
