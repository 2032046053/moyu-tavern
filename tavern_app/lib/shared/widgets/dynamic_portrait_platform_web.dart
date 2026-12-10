import 'dart:js_interop';
import 'dart:ui_web' as ui_web;
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;
import '../../core/platform/web_env_helper.dart';
import '../../features/characters/domain/portrait_media.dart';

int _webPortraitViewCounter = 0;

String _alignmentToCssObjectPosition(Alignment alignment) {
  final xPct = ((alignment.x + 1.0) * 50.0).clamp(0.0, 100.0);
  final yPct = ((alignment.y + 1.0) * 50.0).clamp(0.0, 100.0);
  return '${xPct.toStringAsFixed(1)}% ${yPct.toStringAsFixed(1)}%';
}

/// Web 端静音无缝循环 MP4 / WebM 立绘视图
class PlatformLoopingVideoView extends StatefulWidget {
  const PlatformLoopingVideoView({
    super.key,
    required this.url,
    this.alignment = const Alignment(0, -0.35),
    this.muted = true,
    this.autoplay = true,
    this.circular = false,
    this.fallback,
  });

  final String url;
  final Alignment alignment;
  final bool muted;
  final bool autoplay;
  final bool circular;
  final Widget? fallback;

  @override
  State<PlatformLoopingVideoView> createState() =>
      _PlatformLoopingVideoViewState();
}

class _PlatformLoopingVideoViewState extends State<PlatformLoopingVideoView> {
  late final String _viewType;
  web.HTMLVideoElement? _videoEl;

  @override
  void initState() {
    super.initState();
    _viewType = 'moyu-portrait-video-${++_webPortraitViewCounter}';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) {
      final el = web.HTMLVideoElement()
        ..src = widget.url
        ..autoplay = widget.autoplay
        ..loop = widget.autoplay
        ..muted = widget.muted
        ..defaultMuted = widget.muted
        ..playsInline = true
        ..preload = isMobileUserAgent ? 'metadata' : 'auto';
      // 补齐微信 XWeb / TBS / iOS Safari 全量内联播放属性，防止移动内核劫持原生播放器层触发 CanvasKit 崩溃
      el.setAttribute('playsinline', '');
      el.setAttribute('webkit-playsinline', 'true');
      el.setAttribute('x5-playsinline', 'true');
      el.setAttribute('x5-video-player-type', 'h5-page');
      el.setAttribute('x5-video-player-fullscreen', 'false');
      el.setAttribute('x5-video-orientation', 'portrait');
      el.setAttribute('disablepictureinpicture', '');
      el.setAttribute('disableremoteplayback', '');
      el.setAttribute('controlslist', 'nodownload nofullscreen noremoteplayback');
      if (widget.muted) {
        el.setAttribute('muted', '');
      }
      el.style
        ..width = '100%'
        ..height = '100%'
        ..objectFit = 'cover'
        ..objectPosition = _alignmentToCssObjectPosition(widget.alignment)
        ..pointerEvents = 'none'
        ..display = 'block'
        ..backgroundColor = 'transparent';
      if (widget.circular) {
        el.style
          ..borderRadius = '50%'
          ..overflow = 'hidden';
      }
      _videoEl = el;
      try {
        if (widget.autoplay) {
          el.play();
        } else {
          // 静态头像兜底模式：加载后定格首帧，避免无 posterUrl 的 MP4 头像退化为空白
          el.addEventListener(
            'loadeddata',
            ((web.Event _) {
              try {
                if (el.currentTime < 0.05) {
                  el.currentTime = 0.05;
                }
                el.pause();
              } catch (_) {}
            }).toJS,
          );
        }
      } catch (_) {}
      return el;
    });
  }

  @override
  void didUpdateWidget(covariant PlatformLoopingVideoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final el = _videoEl;
    if (el == null) return;
    if (oldWidget.url != widget.url) {
      el.src = widget.url;
      try {
        el.load();
        if (widget.autoplay) {
          el.play();
        }
      } catch (_) {}
    }
    if (oldWidget.autoplay != widget.autoplay) {
      el.autoplay = widget.autoplay;
      el.loop = widget.autoplay;
      try {
        if (widget.autoplay) {
          el.play();
        } else {
          el.pause();
        }
      } catch (_) {}
    }
    if (oldWidget.alignment != widget.alignment) {
      el.style.objectPosition = _alignmentToCssObjectPosition(widget.alignment);
    }
    if (oldWidget.muted != widget.muted) {
      el.muted = widget.muted;
      el.defaultMuted = widget.muted;
    }
  }

  @override
  void dispose() {
    try {
      // Chromium/WebKit 必须在移除 src 后显式调用 load()，才会立即归还硬件视频解码器与显存帧缓冲，防止切换页面累积 OOM
      _videoEl?.pause();
      _videoEl?.removeAttribute('src');
      _videoEl?.load();
    } catch (_) {}
    _videoEl = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.url.trim().isEmpty) {
      return widget.fallback ?? const SizedBox.shrink();
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.fallback != null) widget.fallback!,
        IgnorePointer(
          child: HtmlElementView(viewType: _viewType),
        ),
      ],
    );
  }
}

/// Web 端透明背景真 Live2D Cubism（.moc3）WebGL 舞台视图
class PlatformLive2dView extends StatefulWidget {
  const PlatformLive2dView({
    super.key,
    required this.playerUrl,
    required this.playerId,
    this.interactive = true,
    this.circular = false,
    this.controller,
    this.fallback,
  });

  final String playerUrl;
  final String playerId;
  final bool interactive;
  final bool circular;
  final TavernLive2dController? controller;
  final Widget? fallback;

  @override
  State<PlatformLive2dView> createState() => _PlatformLive2dViewState();
}

class _PlatformLive2dViewState extends State<PlatformLive2dView> {
  late final String _viewType;
  web.HTMLIFrameElement? _iframe;
  late final JSFunction _messageHandler;

  @override
  void initState() {
    super.initState();
    _viewType = 'moyu-portrait-live2d-${++_webPortraitViewCounter}';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) {
      final frame = web.HTMLIFrameElement()
        ..src = widget.playerUrl;
      frame.setAttribute('allowtransparency', 'true');
      frame.style
        ..width = '100%'
        ..height = '100%'
        ..border = 'none'
        ..background = 'transparent'
        ..display = 'block'
        ..pointerEvents = widget.interactive ? 'auto' : 'none';
      if (widget.circular) {
        frame.style
          ..borderRadius = '50%'
          ..overflow = 'hidden';
      }
      _iframe = frame;
      return frame;
    });

    _messageHandler = ((web.Event event) {
      final msgEvent = event as web.MessageEvent;
      final dartData = msgEvent.data.dartify();
      if (dartData is! Map) return;
      if (dartData['source'] != 'moyu-live2d') return;
      final evPlayerId = dartData['playerId']?.toString() ?? '';
      if (evPlayerId.isNotEmpty && evPlayerId != widget.playerId) return;

      final type = dartData['type']?.toString() ?? '';
      if (type == 'ready') {
        final motions = (dartData['motions'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const <String>[];
        final expressions = (dartData['expressions'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const <String>[];
        widget.controller?.updateStageStatus(
          Live2dStageStatus(
            isReady: true,
            discoveredMotions: motions,
            discoveredExpressions: expressions,
          ),
        );
      } else if (type == 'error') {
        widget.controller?.updateStageStatus(
          Live2dStageStatus(
            isReady: false,
            errorMessage: dartData['message']?.toString() ?? 'Live2D 加载失败',
          ),
        );
      }
    }).toJS;

    web.window.addEventListener('message', _messageHandler);
    _attachController(widget.controller);
  }

  void _attachController(TavernLive2dController? ctrl) {
    ctrl?.attach(
      onTriggerMotion: (group) => _postCommand({
        'action': 'triggerMotion',
        'group': group,
      }),
      onSetExpression: (name) => _postCommand({
        'action': 'setExpression',
        'name': name,
      }),
      onSetTransform: (scale, offsetX, offsetY) => _postCommand({
        'action': 'setTransform',
        'scale': scale,
        'offsetX': offsetX,
        'offsetY': offsetY,
      }),
      onSetInteractive: (flag) {
        _iframe?.style.pointerEvents = flag ? 'auto' : 'none';
        _postCommand({
          'action': 'setInteractive',
          'interactive': flag,
        });
      },
    );
  }

  void _postCommand(Map<String, dynamic> command) {
    final win = _iframe?.contentWindow;
    if (win == null) return;
    final payload = <String, dynamic>{
      'target': 'moyu-live2d',
      'playerId': widget.playerId,
      ...command,
    };
    try {
      win.postMessage(payload.jsify(), '*'.toJS);
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant PlatformLive2dView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.detach();
      _attachController(widget.controller);
    }
    if (oldWidget.playerUrl != widget.playerUrl && _iframe != null) {
      _iframe!.src = widget.playerUrl;
    }
    if (oldWidget.interactive != widget.interactive) {
      _iframe?.style.pointerEvents = widget.interactive ? 'auto' : 'none';
      _postCommand({
        'action': 'setInteractive',
        'interactive': widget.interactive,
      });
    }
  }

  @override
  void dispose() {
    web.window.removeEventListener('message', _messageHandler);
    widget.controller?.detach();
    _iframe = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.playerUrl.trim().isEmpty) {
      return widget.fallback ?? const SizedBox.shrink();
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.fallback != null) widget.fallback!,
        HtmlElementView(viewType: _viewType),
      ],
    );
  }
}
