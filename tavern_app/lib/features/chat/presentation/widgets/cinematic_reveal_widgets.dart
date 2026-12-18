import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../core/motion/tavern_motion_policy.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 静谧赏画生成态悬浮星光胶囊：
/// 生成回复期间自动隐藏杂乱的流式吐字与遮挡层，让玩家清晰欣赏背景动态立绘 / 16:9 剧场大背景，
/// 仅在画面偏下方保留一条极简半透明呼吸胶囊，展示实时耗时并支持一键「暂看对话」或「停止」。
class CinematicGeneratingOverlay extends StatefulWidget {
  const CinematicGeneratingOverlay({
    super.key,
    required this.characterName,
    required this.accentColor,
    required this.onStop,
    this.onPeekMessages,
    this.subtitle = '正在酝酿回复 · 静享立绘时刻',
  });

  final String characterName;
  final Color accentColor;
  final VoidCallback onStop;
  final VoidCallback? onPeekMessages;
  final String subtitle;

  @override
  State<CinematicGeneratingOverlay> createState() =>
      _CinematicGeneratingOverlayState();
}

class _CinematicGeneratingOverlayState extends State<CinematicGeneratingOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  Timer? _elapsedTimer;
  int _elapsedTenths = 0;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);
    _elapsedTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      setState(() => _elapsedTenths++);
    });
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = TavernMotionPolicy.reduceMotion(context);
    final elapsedSec = (_elapsedTenths / 10.0).toStringAsFixed(1);

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: AnimatedBuilder(
            animation: _pulseCtrl,
            builder: (context, child) {
              final glow = reduceMotion ? 0.48 : (0.30 + _pulseCtrl.value * 0.42);
              final tintedDark = Color.alphaBlend(
                widget.accentColor.withOpacityCompat(0.16),
                const Color(0xCC121420),
              );
              return Container(
                key: const Key('cinematic_generating_overlay'),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color.lerp(tintedDark, Colors.white, 0.06)!,
                      tintedDark,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: widget.accentColor.withOpacityCompat(glow),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: widget.accentColor.withOpacityCompat(glow * 0.42),
                      blurRadius: 22,
                      spreadRadius: 0.5,
                    ),
                    BoxShadow(
                      color: Colors.black.withOpacityCompat(0.32),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
                child: child,
              );
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _BreathingOrb(
                  color: widget.accentColor,
                  controller: _pulseCtrl,
                  reduceMotion: reduceMotion,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${widget.characterName} 正在思索…  ${elapsedSec}s',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.0,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          letterSpacing: 0.2,
                        ),
                      ),
                      const SizedBox(height: 1.5),
                      Text(
                        widget.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.2,
                          color: Colors.white.withOpacityCompat(0.76),
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onPeekMessages != null) ...[
                  const SizedBox(width: 8),
                  Tooltip(
                    message: '临时查看历史对话',
                    child: Material(
                      color: Colors.white.withOpacityCompat(0.12),
                      shape: const StadiumBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const Key('cinematic_peek_messages_btn'),
                        onTap: widget.onPeekMessages,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Text(
                            '暂看',
                            style: TextStyle(
                              fontSize: 11.6,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Tooltip(
                  message: '停止本次生成',
                  child: Material(
                    color: Colors.redAccent.withOpacityCompat(0.86),
                    shape: const StadiumBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: const Key('cinematic_stop_generation_btn'),
                      onTap: widget.onStop,
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.stop_rounded,
                              size: 13.5,
                              color: Colors.white,
                            ),
                            SizedBox(width: 2),
                            Text(
                              '停止',
                              style: TextStyle(
                                fontSize: 11.6,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ],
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
    );
  }
}

class _BreathingOrb extends StatelessWidget {
  const _BreathingOrb({
    required this.color,
    required this.controller,
    required this.reduceMotion,
  });

  final Color color;
  final AnimationController controller;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (_, __) {
        final scale = reduceMotion ? 1.0 : (0.86 + controller.value * 0.28);
        return Transform.scale(
          scale: scale,
          child: Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              boxShadow: [
                BoxShadow(
                  color: color.withOpacityCompat(0.75),
                  blurRadius: 10,
                  spreadRadius: 1.5,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 完整生成后优雅浮现动画容器：
/// 当 [animate] 为 true 时执行一次丝滑的淡入 + 轻盈上浮 + 微缩回弹（告别流式逐字抖动），
/// 系统开启「减少动态效果」时自动收敛为纯柔和淡入。
class CinematicMessageReveal extends StatefulWidget {
  const CinematicMessageReveal({
    super.key,
    required this.child,
    this.animate = false,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 460),
    this.slideOffsetY = 16.0,
  });

  final Widget child;
  final bool animate;
  final Duration delay;
  final Duration duration;
  final double slideOffsetY;

  @override
  State<CinematicMessageReveal> createState() => _CinematicMessageRevealState();
}

class _CinematicMessageRevealState extends State<CinematicMessageReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: widget.animate ? 0.0 : 1.0,
    );
    if (widget.animate) {
      _schedulePlay();
    }
  }

  @override
  void didUpdateWidget(covariant CinematicMessageReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate && !oldWidget.animate) {
      _ctrl.value = 0.0;
      _schedulePlay();
    } else if (!widget.animate && _ctrl.value < 1.0) {
      _delayTimer?.cancel();
      _ctrl.value = 1.0;
    }
  }

  void _schedulePlay() {
    _delayTimer?.cancel();
    if (widget.delay == Duration.zero) {
      _ctrl.forward();
      return;
    }
    _delayTimer = Timer(widget.delay, () {
      if (mounted) {
        _ctrl.forward();
      }
    });
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.animate && _ctrl.value >= 1.0) {
      return widget.child;
    }
    final reduceMotion = TavernMotionPolicy.reduceMotion(context);
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final t = Curves.easeOutCubic.transform(_ctrl.value);
        final dy = reduceMotion ? 0.0 : widget.slideOffsetY * (1.0 - t);
        final scale = reduceMotion ? 1.0 : (0.985 + 0.015 * t);
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, dy),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.topCenter,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}
