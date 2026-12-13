import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/platform/desktop_window_helper.dart';

/// 检测当前是否处于 Flutter Widget 自动化测试环境中。
/// 在测试环境下禁用无限循环的 `repeat()` 动画，防止 `pumpAndSettle()` 发生超时。
bool _isStudioWidgetTest() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

/// (A) 桌面端 3D 透视倾斜与指针追光高定卡片组件
///
/// 支持鼠标悬停时的 3D 透视微倾、丝滑弹性复位、内部局部光标追光光晕、
/// 聚焦/悬停时的双色流光渐变边框、双层柔和霓虹外发光以及 -3px 微幅悬浮抬升。
class DesktopTiltSpotlightCard extends StatefulWidget {
  const DesktopTiltSpotlightCard({
    super.key,
    required this.child,
    this.borderRadius = 20,
    required this.accentColor,
    required this.secondaryColor,
    required this.surfaceColor,
    required this.borderColor,
    this.isDark = true,
    this.enabled = true,
    this.focused = false,
    this.maxTilt = 0.022,
    this.onTap,
    this.onHoverChanged,
  });

  /// 卡片内部子组件
  final Widget child;

  /// 圆角半径，默认 20
  final double borderRadius;

  /// 主强调色
  final Color accentColor;

  /// 次强调色（用于流光渐变与双层投影过渡）
  final Color secondaryColor;

  /// 卡片背景底色
  final Color surfaceColor;

  /// 默认静态边框色
  final Color borderColor;

  /// 是否为暗色主题模式（影响高光与阴影混合透明度）
  final bool isDark;

  /// 是否启用交互（悬停倾斜、追光与点击）
  final bool enabled;

  /// 是否处于激活/选中聚焦状态
  final bool focused;

  /// 最大 3D 透视倾斜弧度，默认 0.042
  final double maxTilt;

  /// 点击回调
  final VoidCallback? onTap;

  /// 悬停状态变化回调
  final ValueChanged<bool>? onHoverChanged;

  @override
  State<DesktopTiltSpotlightCard> createState() =>
      _DesktopTiltSpotlightCardState();
}

class _DesktopTiltSpotlightCardState extends State<DesktopTiltSpotlightCard>
    with SingleTickerProviderStateMixin {
  /// 驱动倾斜角与悬停进度平滑插值的控制器
  late final AnimationController _hoverController;
  late final Animation<double> _easeAnimation;

  /// 鼠标是否正悬停在卡片上方
  bool _isHovered = false;

  /// 当前鼠标相对卡片左上角的局部坐标（用 ValueNotifier 驱动局部重绘，告别整卡 setState）
  final ValueNotifier<Offset> _pointerNotifier = ValueNotifier<Offset>(Offset.zero);

  /// 卡片最近一次渲染尺寸
  Size _cardSize = Size.zero;

  /// 目标倾斜角度（X 轴与 Y 轴，单位：弧度）
  double _targetTiltX = 0.0;
  double _targetTiltY = 0.0;

  /// 离开悬停前记录的倾斜起始角，用于平滑弹性回正
  double _releaseStartTiltX = 0.0;
  double _releaseStartTiltY = 0.0;

  @override
  void initState() {
    super.initState();
    _hoverController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      reverseDuration: const Duration(milliseconds: 420),
    );
    _easeAnimation = CurvedAnimation(
      parent: _hoverController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeOutBack,
    );
  }

  @override
  void didUpdateWidget(covariant DesktopTiltSpotlightCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _isHovered) {
      _handlePointerExit();
    }
  }

  @override
  void dispose() {
    _hoverController.dispose();
    _pointerNotifier.dispose();
    super.dispose();
  }

  /// 计算当前帧实际的 X/Y 倾斜角度
  Offset _resolveCurrentTilt() {
    final double t = _easeAnimation.value;
    if (_isHovered) {
      return Offset(_targetTiltX * t, _targetTiltY * t);
    } else {
      return Offset(_releaseStartTiltX * t, _releaseStartTiltY * t);
    }
  }

  /// 处理鼠标进入区域
  void _handlePointerEnter(PointerEvent event) {
    if (!widget.enabled) return;
    _isHovered = true;
    _updateTiltFromPosition(event.localPosition);
    _pointerNotifier.value = event.localPosition;
    _hoverController.forward();
    widget.onHoverChanged?.call(true);
  }

  /// 处理鼠标在卡片内移动（仅更新局部指针通知器，零整卡 setState）
  void _handlePointerHover(PointerEvent event) {
    if (!widget.enabled) return;
    _updateTiltFromPosition(event.localPosition);
    _pointerNotifier.value = event.localPosition;
  }

  /// 处理鼠标离开区域，记录当前角度并执行弹性回正
  void _handlePointerExit() {
    if (!_isHovered) return;
    final Offset current = _resolveCurrentTilt();
    _isHovered = false;
    _releaseStartTiltX = current.dx;
    _releaseStartTiltY = current.dy;
    _targetTiltX = 0.0;
    _targetTiltY = 0.0;
    _hoverController.reverse(from: 1.0);
    widget.onHoverChanged?.call(false);
  }

  /// 根据局部坐标计算归一化偏移并映射至 [-maxTilt, maxTilt]
  void _updateTiltFromPosition(Offset pos) {
    if (_cardSize.width <= 0 || _cardSize.height <= 0) return;
    final double nx = ((pos.dx / _cardSize.width) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final double ny = ((pos.dy / _cardSize.height) * 2.0 - 1.0).clamp(-1.0, 1.0);
    // 鼠标在上方时卡片顶部向后倾（rotateX > 0），鼠标在右侧时右侧向后倾（rotateY < 0）
    _targetTiltX = -ny * widget.maxTilt;
    _targetTiltY = nx * widget.maxTilt;
  }

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(widget.borderRadius);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[
            _easeAnimation,
            _pointerNotifier,
          ]),
          child: widget.child,
          builder: (BuildContext context, Widget? cachedChild) {
            final Offset localPointer = _pointerNotifier.value;
            final bool activeNow =
                widget.enabled && (_isHovered || widget.focused);
            final double hoverProgress =
                widget.enabled ? _easeAnimation.value.clamp(0.0, 1.0) : 0.0;
            final double activeStrength = widget.focused
                ? math.max(hoverProgress, 0.72)
                : hoverProgress;

            final Offset tilt =
                widget.enabled ? _resolveCurrentTilt() : Offset.zero;
            final double liftY = -2.5 * hoverProgress;

            // 构造克制的 3D 透视变换矩阵（中心对齐，轻微景深与上浮）
            final Matrix4 transform = Matrix4.identity()
              ..setEntry(3, 2, 0.0011)
              ..translateByDouble(0.0, liftY, 0.0, 1.0)
              ..rotateX(tilt.dx)
              ..rotateY(tilt.dy);

            final double glowAlphaPrimary = widget.isDark
                ? (0.20 * activeStrength)
                : (0.12 * activeStrength);
            final double baseShadowAlpha = widget.isDark ? 0.34 : 0.07;

            return Transform(
              transform: transform,
              alignment: Alignment.center,
              child: MouseRegion(
                cursor: widget.enabled && widget.onTap != null
                    ? SystemMouseCursors.click
                    : MouseCursor.defer,
                onEnter: _handlePointerEnter,
                onHover: _handlePointerHover,
                onExit: (_) => _handlePointerExit(),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.enabled ? widget.onTap : null,
                  child: _SizeReporter(
                    onSizeChanged: (Size size) => _cardSize = size,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: widget.surfaceColor,
                        borderRadius: radius,
                        boxShadow: <BoxShadow>[
                          // 精致单层主投影（悬停时自然过渡为主色柔光，降低 GPU 模糊开销）
                          BoxShadow(
                            color: activeStrength > 0.05
                                ? Color.lerp(
                                    Colors.black
                                        .withValues(alpha: baseShadowAlpha),
                                    widget.accentColor
                                        .withValues(alpha: glowAlphaPrimary),
                                    activeStrength * 0.65,
                                  )!
                                : Colors.black
                                    .withValues(alpha: baseShadowAlpha),
                            blurRadius: 18 + (8 * hoverProgress),
                            offset: Offset(0, 8 + (3 * hoverProgress)),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: radius,
                        child: Stack(
                          fit: StackFit.passthrough,
                          children: <Widget>[
                            // 卡片主体内容（由 AnimatedBuilder.child 缓存，鼠标移动零重建）
                            if (cachedChild != null) cachedChild,

                            // 内部前景光标追光光晕层（完全忽略指针事件）
                            if (widget.enabled && hoverProgress > 0.005)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: RepaintBoundary(
                                    child: CustomPaint(
                                      painter: _CardSpotlightPainter(
                                        pointer: localPointer,
                                        accentColor: widget.accentColor,
                                        secondaryColor: widget.secondaryColor,
                                        intensity: hoverProgress,
                                        isDark: widget.isDark,
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                            // 静态边框与流光渐变高光边框层（完全忽略指针事件）
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    painter: _CardGradientBorderPainter(
                                      borderRadius: widget.borderRadius,
                                      baseBorderColor: widget.borderColor,
                                      accentColor: widget.accentColor,
                                      secondaryColor: widget.secondaryColor,
                                      pointer: localPointer,
                                      activeStrength:
                                          activeNow ? activeStrength : 0.0,
                                      isHovered: _isHovered && widget.enabled,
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
            );
          },
        );
      },
    );
  }
}

/// 内部辅助组件：在布局阶段无感采集子组件尺寸，避免访问全局 BuildContext
class _SizeReporter extends StatefulWidget {
  const _SizeReporter({
    required this.onSizeChanged,
    required this.child,
  });

  final ValueChanged<Size> onSizeChanged;
  final Widget child;

  @override
  State<_SizeReporter> createState() => _SizeReporterState();
}

class _SizeReporterState extends State<_SizeReporter> {
  Size? _lastSize;

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final RenderObject? renderObject = context.findRenderObject();
      if (renderObject is RenderBox && renderObject.hasSize) {
        final Size newSize = renderObject.size;
        if (_lastSize != newSize) {
          _lastSize = newSize;
          widget.onSizeChanged(newSize);
        }
      }
    });
    return widget.child;
  }
}

/// 绘制卡片内部跟随光标移动的柔和双色径向光晕
class _CardSpotlightPainter extends CustomPainter {
  const _CardSpotlightPainter({
    required this.pointer,
    required this.accentColor,
    required this.secondaryColor,
    required this.intensity,
    required this.isDark,
  });

  final Offset pointer;
  final Color accentColor;
  final Color secondaryColor;
  final double intensity;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0.0) return;

    final double maxDim = math.max(size.width, size.height);
    final double radius = math.max(140.0, maxDim * 0.62);

    final double coreAlpha = (isDark ? 0.16 : 0.11) * intensity;
    final double midAlpha = (isDark ? 0.07 : 0.045) * intensity;

    final Paint spotlightPaint = Paint()
      ..shader = RadialGradient(
        center: Alignment.center,
        radius: 0.5,
        colors: <Color>[
          accentColor.withValues(alpha: coreAlpha),
          secondaryColor.withValues(alpha: midAlpha),
          secondaryColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(
        Rect.fromCircle(center: pointer, radius: radius),
      );

    canvas.drawRect(Offset.zero & size, spotlightPaint);
  }

  @override
  bool shouldRepaint(covariant _CardSpotlightPainter oldDelegate) {
    return oldDelegate.pointer != pointer ||
        oldDelegate.intensity != intensity ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.isDark != isDark;
  }
}

/// 绘制卡片静态细边框及悬停/聚焦时的双色流光渐变边框
class _CardGradientBorderPainter extends CustomPainter {
  const _CardGradientBorderPainter({
    required this.borderRadius,
    required this.baseBorderColor,
    required this.accentColor,
    required this.secondaryColor,
    required this.pointer,
    required this.activeStrength,
    required this.isHovered,
  });

  final double borderRadius;
  final Color baseBorderColor;
  final Color accentColor;
  final Color secondaryColor;
  final Offset pointer;
  final double activeStrength;
  final bool isHovered;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final double strokeWidth = 1.0 + (0.35 * activeStrength);
    final RRect rrect = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(strokeWidth * 0.5),
      Radius.circular(math.max(0.0, borderRadius - strokeWidth * 0.5)),
    );

    // 1. 绘制基础边框
    final Paint basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = baseBorderColor.withValues(
        alpha: (baseBorderColor.a * (1.0 - activeStrength * 0.45)).clamp(0.0, 1.0),
      );
    canvas.drawRRect(rrect, basePaint);

    // 2. 当处于悬停或聚焦状态时，叠加流光渐变边框
    if (activeStrength > 0.01) {
      final Alignment beginAlign;
      final Alignment endAlign;
      if (isHovered && size.width > 0 && size.height > 0) {
        final double nx = ((pointer.dx / size.width) * 2.0 - 1.0).clamp(-1.0, 1.0);
        final double ny = ((pointer.dy / size.height) * 2.0 - 1.0).clamp(-1.0, 1.0);
        beginAlign = Alignment(nx, ny);
        endAlign = Alignment(-nx, -ny);
      } else {
        beginAlign = Alignment.topLeft;
        endAlign = Alignment.bottomRight;
      }

      final Paint glowBorderPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..shader = LinearGradient(
          begin: beginAlign,
          end: endAlign,
          colors: <Color>[
            accentColor.withValues(alpha: (0.92 * activeStrength).clamp(0.0, 1.0)),
            secondaryColor.withValues(alpha: (0.78 * activeStrength).clamp(0.0, 1.0)),
            accentColor.withValues(alpha: (0.28 * activeStrength).clamp(0.0, 1.0)),
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(Offset.zero & size);

      canvas.drawRRect(rrect, glowBorderPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _CardGradientBorderPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.baseBorderColor != baseBorderColor ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.pointer != pointer ||
        oldDelegate.activeStrength != activeStrength ||
        oldDelegate.isHovered != isHovered;
  }
}

/// (B) 桌面端 1.5px 高定极光流光发丝线组件
///
/// 横向平滑流动的双色高光波纹，两端自然羽化消隐，适用于无边框桌面顶栏底缘或内容分割装饰。
class DesktopAuroraBorderLine extends StatefulWidget {
  const DesktopAuroraBorderLine({
    super.key,
    required this.primaryColor,
    required this.secondaryColor,
    this.height = 1.5,
    this.animate = true,
    this.opacity = 0.85,
  });

  /// 主极光颜色
  final Color primaryColor;

  /// 次极光颜色
  final Color secondaryColor;

  /// 发丝线高度，默认 1.5px
  final double height;

  /// 是否开启动态波纹流动（Widget 测试环境下自动保持静态优雅渲染）
  final bool animate;

  /// 整体不透明度，默认 0.85
  final double opacity;

  @override
  State<DesktopAuroraBorderLine> createState() =>
      _DesktopAuroraBorderLineState();
}

class _DesktopAuroraBorderLineState extends State<DesktopAuroraBorderLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 5200),
      value: 0.35, // 静态默认停留在一个视觉平衡的黄金相位点
    );
    desktopResizingNotifier.addListener(_syncAnimationState);
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant DesktopAuroraBorderLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) {
      _syncAnimationState();
    }
  }

  void _syncAnimationState() {
    if (widget.animate &&
        !desktopResizingNotifier.value &&
        !_isStudioWidgetTest()) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
  }

  @override
  void dispose() {
    desktopResizingNotifier.removeListener(_syncAnimationState);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double effectiveOpacity = widget.opacity.clamp(0.0, 1.0);
    if (effectiveOpacity <= 0.0 || widget.height <= 0.0) {
      return SizedBox(height: math.max(0.0, widget.height));
    }

    return RepaintBoundary(
      child: SizedBox(
        width: double.infinity,
        height: widget.height,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (BuildContext context, _) {
            return CustomPaint(
              painter: _AuroraHairlinePainter(
                progress: _controller.value,
                primaryColor: widget.primaryColor,
                secondaryColor: widget.secondaryColor,
                opacity: effectiveOpacity,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 绘制极光发丝线的底层氛围线与双色穿梭高光波纹
class _AuroraHairlinePainter extends CustomPainter {
  const _AuroraHairlinePainter({
    required this.progress,
    required this.primaryColor,
    required this.secondaryColor,
    required this.opacity,
  });

  final double progress;
  final Color primaryColor;
  final Color secondaryColor;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final Rect rect = Offset.zero & size;

    // 1. 底层常驻微光发丝基底（两端渐隐）
    final Paint baseHairlinePaint = Paint()
      ..shader = LinearGradient(
        colors: <Color>[
          primaryColor.withValues(alpha: 0.0),
          primaryColor.withValues(alpha: 0.22 * opacity),
          secondaryColor.withValues(alpha: 0.22 * opacity),
          secondaryColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.25, 0.75, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, baseHairlinePaint);

    // 2. 第一道主极光流动波峰（从左向右平滑循环穿越）
    final double wave1Center = -0.35 + progress * 1.70;
    final Paint primaryWavePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment(wave1Center - 0.35, 0.0),
        end: Alignment(wave1Center + 0.35, 0.0),
        colors: <Color>[
          primaryColor.withValues(alpha: 0.0),
          primaryColor.withValues(alpha: 0.75 * opacity),
          Color.lerp(primaryColor, Colors.white, 0.35)!
              .withValues(alpha: 0.95 * opacity),
          secondaryColor.withValues(alpha: 0.72 * opacity),
          secondaryColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.28, 0.50, 0.72, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, primaryWavePaint);

    // 3. 第二道错相次极光谐波（增加流动层次与呼吸韵律）
    final double shiftedProgress = (progress + 0.48) % 1.0;
    final double wave2Center = -0.30 + shiftedProgress * 1.60;
    final Paint secondaryWavePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment(wave2Center - 0.28, 0.0),
        end: Alignment(wave2Center + 0.28, 0.0),
        colors: <Color>[
          secondaryColor.withValues(alpha: 0.0),
          secondaryColor.withValues(alpha: 0.55 * opacity),
          primaryColor.withValues(alpha: 0.45 * opacity),
          primaryColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.42, 0.65, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, secondaryWavePaint);
  }

  @override
  bool shouldRepaint(covariant _AuroraHairlinePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.opacity != opacity;
  }
}

/// (C) 桌面端全屏三层景深星尘与微光四芒星粒子舞台
///
/// 使用 `IgnorePointer` + `RepaintBoundary` 隔离渲染，不阻塞任何鼠标或键盘交互。
/// 包含远景微尘、中景柔光星点与近景四芒星闪耀三层结构，响应 `parallax` (-1..1) 产生细腻视差。
class DesktopAmbientStardustStage extends StatefulWidget {
  const DesktopAmbientStardustStage({
    super.key,
    required this.primaryColor,
    required this.secondaryColor,
    this.isDark = true,
    this.parallax = Offset.zero,
    this.density = 26,
    this.enabled = true,
  });

  /// 主星尘光晕色
  final Color primaryColor;

  /// 次星尘光晕色
  final Color secondaryColor;

  /// 是否为暗色背景（自动校准粒子亮度与对比度）
  final bool isDark;

  /// 外部传入的归一化视差偏移，推荐范围 [-1.0, 1.0]
  final Offset parallax;

  /// 基准粒子密度数量，默认 26
  final int density;

  /// 是否启用星尘舞台
  final bool enabled;

  @override
  State<DesktopAmbientStardustStage> createState() =>
      _DesktopAmbientStardustStageState();
}

class _DesktopAmbientStardustStageState
    extends State<DesktopAmbientStardustStage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ambientController;
  late List<_StardustParticle> _particles;

  @override
  void initState() {
    super.initState();
    _ambientController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
      value: 0.25, // 测试环境或静态时的初始相位
    );
    _particles = _generateParticles(widget.density);
    desktopResizingNotifier.addListener(_syncAnimationState);
    _syncAnimationState();
  }

  @override
  void didUpdateWidget(covariant DesktopAmbientStardustStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.density != widget.density) {
      _particles = _generateParticles(widget.density);
    }
    if (oldWidget.enabled != widget.enabled) {
      _syncAnimationState();
    }
  }

  void _syncAnimationState() {
    if (widget.enabled &&
        !desktopResizingNotifier.value &&
        !_isStudioWidgetTest()) {
      if (!_ambientController.isAnimating) {
        _ambientController.repeat();
      }
    } else {
      if (_ambientController.isAnimating) {
        _ambientController.stop();
      }
    }
  }

  @override
  void dispose() {
    desktopResizingNotifier.removeListener(_syncAnimationState);
    _ambientController.dispose();
    super.dispose();
  }

  /// 使用固定随机种子生成确定性分布的三层景深粒子，确保布局稳定无跳变
  List<_StardustParticle> _generateParticles(int rawDensity) {
    final int count = rawDensity.clamp(0, 160);
    if (count == 0) return const <_StardustParticle>[];

    final math.Random rng = math.Random(20260350);
    return List<_StardustParticle>.generate(count, (int index) {
      // 按比例划分远景(0)、中景(1)、近景(2)三层景深
      final double layerRoll = rng.nextDouble();
      final int depthLayer;
      if (layerRoll < 0.48) {
        depthLayer = 0; // 远景微尘
      } else if (layerRoll < 0.82) {
        depthLayer = 1; // 中景星点
      } else {
        depthLayer = 2; // 近景四芒星
      }

      final double baseRadius = switch (depthLayer) {
        0 => 0.8 + rng.nextDouble() * 0.9,
        1 => 1.4 + rng.nextDouble() * 1.3,
        _ => 2.6 + rng.nextDouble() * 2.2,
      };

      return _StardustParticle(
        normalizedX: rng.nextDouble(),
        normalizedY: rng.nextDouble(),
        depthLayer: depthLayer,
        radius: baseRadius,
        phase: rng.nextDouble() * math.pi * 2.0,
        twinkleFrequency: 1.0 + rng.nextInt(3).toDouble(),
        driftAmplitudeX: (0.006 + rng.nextDouble() * 0.012) * (depthLayer + 1),
        driftAmplitudeY: (0.008 + rng.nextDouble() * 0.014) * (depthLayer + 1),
        useSecondaryColor: rng.nextBool(),
        isFourPointStar: depthLayer == 2 || (depthLayer == 1 && rng.nextDouble() < 0.25),
        baseOpacity: 0.28 + rng.nextDouble() * 0.52,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final double vw = MediaQuery.sizeOf(context).width;
    final int maxCap = vw < 1024
        ? 0
        : (vw < 1280 ? 6 : (vw < 1440 ? 10 : 16));
    if (!widget.enabled || _particles.isEmpty || maxCap == 0) {
      return const SizedBox.shrink();
    }
    final List<_StardustParticle> visibleParticles = _particles.length > maxCap
        ? _particles.sublist(0, maxCap)
        : _particles;

    final Offset clampedParallax = Offset(
      widget.parallax.dx.clamp(-1.0, 1.0),
      widget.parallax.dy.clamp(-1.0, 1.0),
    );

    return IgnorePointer(
      child: RepaintBoundary(
        child: TweenAnimationBuilder<Offset>(
          tween: Tween<Offset>(end: clampedParallax),
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          builder: (BuildContext context, Offset smoothParallax, _) {
            return AnimatedBuilder(
              animation: _ambientController,
              builder: (BuildContext context, _) {
                return CustomPaint(
                  size: Size.infinite,
                  painter: _StardustStagePainter(
                    particles: visibleParticles,
                    timeProgress: _ambientController.value,
                    parallax: smoothParallax,
                    primaryColor: widget.primaryColor,
                    secondaryColor: widget.secondaryColor,
                    isDark: widget.isDark,
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// 单个星尘粒子的数据模型
class _StardustParticle {
  const _StardustParticle({
    required this.normalizedX,
    required this.normalizedY,
    required this.depthLayer,
    required this.radius,
    required this.phase,
    required this.twinkleFrequency,
    required this.driftAmplitudeX,
    required this.driftAmplitudeY,
    required this.useSecondaryColor,
    required this.isFourPointStar,
    required this.baseOpacity,
  });

  final double normalizedX;
  final double normalizedY;

  /// 0 = 远景层, 1 = 中景层, 2 = 近景层
  final int depthLayer;
  final double radius;
  final double phase;
  final double twinkleFrequency;
  final double driftAmplitudeX;
  final double driftAmplitudeY;
  final bool useSecondaryColor;
  final bool isFourPointStar;
  final double baseOpacity;
}

/// 绘制三层景深星尘漂移、呼吸闪烁与近景微光四芒星
class _StardustStagePainter extends CustomPainter {
  const _StardustStagePainter({
    required this.particles,
    required this.timeProgress,
    required this.parallax,
    required this.primaryColor,
    required this.secondaryColor,
    required this.isDark,
  });

  final List<_StardustParticle> particles;
  final double timeProgress;
  final Offset parallax;
  final Color primaryColor;
  final Color secondaryColor;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final double cycleAngle = timeProgress * math.pi * 2.0;
    final Paint dotPaint = Paint()..style = PaintingStyle.fill;
    final Paint haloPaint = Paint()..style = PaintingStyle.fill;
    final Paint starPaint = Paint()..style = PaintingStyle.fill;

    // 各景深层对应的视差最大像素位移（远景微动，近景深邃）
    const List<double> layerParallaxPx = <double>[8.0, 20.0, 38.0];
    final double themeBoost = isDark ? 1.0 : 0.72;

    for (final _StardustParticle p in particles) {
      // 1. 缓慢周期性布朗/轨道悬浮漂移
      final double driftX =
          math.sin(cycleAngle + p.phase) * p.driftAmplitudeX * size.width;
      final double driftY =
          math.cos(cycleAngle + p.phase * 1.3) * p.driftAmplitudeY * size.height;

      // 2. 景深视差偏移
      final double parallaxFactor = layerParallaxPx[p.depthLayer];
      final double pxOffsetX = -parallax.dx * parallaxFactor;
      final double pxOffsetY = -parallax.dy * parallaxFactor;

      // 3. 边界环绕映射，确保视差移动时边缘不留空洞
      final double rawX = p.normalizedX * size.width + driftX + pxOffsetX;
      final double rawY = p.normalizedY * size.height + driftY + pxOffsetY;
      final double x = ((rawX % size.width) + size.width) % size.width;
      final double y = ((rawY % size.height) + size.height) % size.height;
      final Offset center = Offset(x, y);

      // 4. 呼吸闪烁亮度曲线
      final double twinkleWave =
          0.5 + 0.5 * math.sin(cycleAngle * p.twinkleFrequency + p.phase);
      final double alpha = (p.baseOpacity * (0.35 + 0.65 * twinkleWave) * themeBoost)
          .clamp(0.0, 1.0);

      final Color baseColor =
          p.useSecondaryColor ? secondaryColor : primaryColor;
      final Color coreColor = Color.lerp(
        baseColor,
        isDark ? Colors.white : baseColor,
        0.42 * twinkleWave,
      )!;

      // 5. 中景与近景绘制柔和外光晕
      if (p.depthLayer >= 1) {
        final double haloRadius = p.radius * (2.6 + twinkleWave * 1.1);
        haloPaint.color = baseColor.withValues(alpha: alpha * 0.22);
        canvas.drawCircle(center, haloRadius, haloPaint);
      }

      // 6. 近景或高亮粒子绘制高定四芒星，其余绘制柔光圆点
      if (p.isFourPointStar) {
        final double starScale = 0.82 + 0.32 * twinkleWave;
        final double outerArm = p.radius * 2.15 * starScale;
        final double innerWaist = p.radius * 0.34 * starScale;

        starPaint.color = coreColor.withValues(alpha: alpha);
        _drawFourPointStar(canvas, center, outerArm, innerWaist, starPaint);
      } else {
        dotPaint.color = coreColor.withValues(alpha: alpha);
        canvas.drawCircle(center, p.radius, dotPaint);
      }
    }
  }

  /// 绘制精致凹弧四芒星路径
  void _drawFourPointStar(
    Canvas canvas,
    Offset center,
    double outerRadius,
    double innerRadius,
    Paint paint,
  ) {
    final Path path = Path()
      ..moveTo(center.dx, center.dy - outerRadius)
      ..quadraticBezierTo(
        center.dx + innerRadius * 0.55,
        center.dy - innerRadius * 0.55,
        center.dx + outerRadius,
        center.dy,
      )
      ..quadraticBezierTo(
        center.dx + innerRadius * 0.55,
        center.dy + innerRadius * 0.55,
        center.dx,
        center.dy + outerRadius,
      )
      ..quadraticBezierTo(
        center.dx - innerRadius * 0.55,
        center.dy + innerRadius * 0.55,
        center.dx - outerRadius,
        center.dy,
      )
      ..quadraticBezierTo(
        center.dx - innerRadius * 0.55,
        center.dy - innerRadius * 0.55,
        center.dx,
        center.dy - outerRadius,
      )
      ..close();

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _StardustStagePainter oldDelegate) {
    return oldDelegate.timeProgress != timeProgress ||
        oldDelegate.parallax != parallax ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.isDark != isDark ||
        oldDelegate.particles != particles;
  }
}
