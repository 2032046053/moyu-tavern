import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:tavern_portrait_host/tavern_portrait_host.dart';
import 'package:webview_windows/webview_windows.dart';

import '../../core/platform/windows_webview_env.dart';
import '../../core/platform/desktop_window_helper.dart';
import '../../core/platform/windows_media_cache.dart';
import '../../features/characters/domain/portrait_media.dart';

bool get _canUseAndroidPlatformView =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.android &&
    !Platform.environment.containsKey('FLUTTER_TEST');

bool get _canUseWindowsNativeMedia =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.windows &&
    !Platform.environment.containsKey('FLUTTER_TEST');

/// Android / Windows 原生静音循环 MP4 立绘视图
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
  MethodChannel? _channel;

  @override
  void didUpdateWidget(covariant PlatformLoopingVideoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url && _channel != null) {
      _channel!.invokeMethod<void>('setUrl', {'url': widget.url});
    }
  }

  @override
  void dispose() {
    _channel = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cleanUrl = widget.url.trim();
    if (cleanUrl.isEmpty) {
      return widget.fallback ?? const SizedBox.shrink();
    }

    if (_canUseWindowsNativeMedia) {
      return _WindowsLoopingVideoStage(
        url: cleanUrl,
        alignment: widget.alignment,
        muted: widget.muted,
        autoplay: widget.autoplay,
        circular: widget.circular,
        fallback: widget.fallback,
      );
    }

    if (!_canUseAndroidPlatformView) {
      return widget.fallback ?? const SizedBox.shrink();
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.fallback != null) widget.fallback!,
        IgnorePointer(
          child: AndroidView(
            viewType: TavernPortraitHostChannels.videoViewType,
            creationParams: <String, dynamic>{
              'url': cleanUrl,
              'alignmentX': widget.alignment.x,
              'alignmentY': widget.alignment.y,
              'muted': widget.muted,
              'circular': widget.circular,
            },
            creationParamsCodec: const StandardMessageCodec(),
            onPlatformViewCreated: (int viewId) {
              _channel = MethodChannel(
                TavernPortraitHostChannels.videoControlChannel(viewId),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Windows 原生硬件解码静音循环视频舞台（基于 media_kit / libmpv）
class _WindowsLoopingVideoStage extends StatefulWidget {
  const _WindowsLoopingVideoStage({
    required this.url,
    required this.alignment,
    required this.muted,
    required this.autoplay,
    required this.circular,
    this.fallback,
  });

  final String url;
  final Alignment alignment;
  final bool muted;
  final bool autoplay;
  final bool circular;
  final Widget? fallback;

  @override
  State<_WindowsLoopingVideoStage> createState() =>
      _WindowsLoopingVideoStageState();
}

class _WindowsLoopingVideoStageState extends State<_WindowsLoopingVideoStage> {
  late final Player _player;
  late final VideoController _videoController;
  StreamSubscription<int?>? _widthSub;
  bool _hasVideoFrame = false;
  bool _tickerActive = true;
  bool _pausedForLiveResize = false;
  bool _mediaOpened = false;
  int _openGeneration = 0;

  void _syncPlaybackState() {
    if (!_mediaOpened) return;
    if (widget.autoplay && _tickerActive && !_pausedForLiveResize) {
      _player.play();
    } else {
      _player.pause();
    }
  }

  void _handleLiveDragResizeChanged() {
    final next = desktopLiveDragResizingNotifier.value;
    if (next == _pausedForLiveResize) return;
    _pausedForLiveResize = next;
    _syncPlaybackState();
  }

  @override
  void initState() {
    super.initState();
    _pausedForLiveResize = desktopLiveDragResizingNotifier.value;
    desktopLiveDragResizingNotifier.addListener(_handleLiveDragResizeChanged);
    _player = Player(
      configuration: const PlayerConfiguration(
        logLevel: MPVLogLevel.error,
        // 短循环立绘 MP4 无需默认 32MB 大缓冲，收敛至 4MB 大幅降低 Windows 端内存占用
        bufferSize: 4 * 1024 * 1024,
      ),
    );
    _videoController = VideoController(_player);
    _widthSub = _player.stream.width.listen((w) {
      if ((w ?? 0) > 0 && !_hasVideoFrame && mounted) {
        setState(() => _hasVideoFrame = true);
      }
    });
    _openMedia(widget.url);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.of(context);
    if (active != _tickerActive) {
      _tickerActive = active;
      _syncPlaybackState();
    }
  }

  Future<void> _openMedia(String rawUrl) async {
    final resolved = resolveTavernMediaUrl(rawUrl);
    if (resolved.isEmpty) return;
    final gen = ++_openGeneration;
    try {
      final playable = await resolveWindowsCachedMediaPath(resolved);
      if (!mounted || gen != _openGeneration) return;
      await _player.setPlaylistMode(PlaylistMode.loop);
      await _player.setVolume(widget.muted ? 0.0 : 100.0);
      final shouldPlay =
          widget.autoplay && _tickerActive && !_pausedForLiveResize;
      await _player.open(Media(playable), play: shouldPlay);
      _mediaOpened = true;
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant _WindowsLoopingVideoStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _hasVideoFrame = false;
      _mediaOpened = false;
      _openMedia(widget.url);
    }
    if (oldWidget.muted != widget.muted) {
      _player.setVolume(widget.muted ? 0.0 : 100.0);
    }
    if (oldWidget.autoplay != widget.autoplay && _mediaOpened) {
      _syncPlaybackState();
    }
  }

  @override
  void dispose() {
    desktopLiveDragResizingNotifier.removeListener(
      _handleLiveDragResizeChanged,
    );
    _openGeneration++;
    _widthSub?.cancel();
    // 预补充主 UI 线程 COM STA 引用计数，抵消 5 秒后 media_kit 在主线程执行
    // mpv_terminate_destroy -> ao_wasapi::hotplug_uninit() 的非对称 CoUninitialize()
    unawaited(retainDesktopComSta());
    _player.stop();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget content = Stack(
      fit: StackFit.expand,
      children: [
        if (widget.fallback != null) widget.fallback!,
        IgnorePointer(
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            opacity: _hasVideoFrame ? 1.0 : 0.0,
            child: Video(
              controller: _videoController,
              fit: BoxFit.cover,
              alignment: widget.alignment,
              controls: NoVideoControls,
              fill: Colors.transparent,
            ),
          ),
        ),
      ],
    );
    if (widget.circular) {
      content = ClipOval(child: content);
    }
    return content;
  }
}

/// Android / Windows 原生透明 WebGL 真 Live2D Cubism（.moc3）舞台视图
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
  MethodChannel? _channel;

  void _attachController(TavernLive2dController? ctrl) {
    ctrl?.attach(
      onTriggerMotion: (group) {
        _channel?.invokeMethod<void>('triggerMotion', {'group': group});
      },
      onSetExpression: (name) {
        _channel?.invokeMethod<void>('setExpression', {'name': name});
      },
      onSetTransform: (scale, offsetX, offsetY) {
        _channel?.invokeMethod<void>('setTransform', {
          'scale': scale,
          'offsetX': offsetX,
          'offsetY': offsetY,
        });
      },
      onSetInteractive: (flag) {
        _channel?.invokeMethod<void>('setInteractive', {'interactive': flag});
      },
    );
  }

  void _handleNativeEvent(dynamic raw) {
    if (raw is! String || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final type = decoded['type']?.toString() ?? '';
      if (type == 'ready') {
        final motions = (decoded['motions'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const <String>[];
        final expressions = (decoded['expressions'] as List?)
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
            errorMessage: decoded['message']?.toString() ?? 'Live2D 加载失败',
          ),
        );
      }
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    if (_canUseAndroidPlatformView) {
      _attachController(widget.controller);
    }
  }

  @override
  void didUpdateWidget(covariant PlatformLive2dView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_canUseAndroidPlatformView) {
      if (oldWidget.controller != widget.controller) {
        oldWidget.controller?.detach();
        _attachController(widget.controller);
      }
      if (oldWidget.playerUrl != widget.playerUrl && _channel != null) {
        _channel!.invokeMethod<void>('loadUrl', {'url': widget.playerUrl});
      }
      if (oldWidget.interactive != widget.interactive && _channel != null) {
        _channel!.invokeMethod<void>(
          'setInteractive',
          {'interactive': widget.interactive},
        );
      }
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    _channel = null;
    if (_canUseAndroidPlatformView) {
      widget.controller?.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cleanUrl = widget.playerUrl.trim();
    if (cleanUrl.isEmpty) {
      return widget.fallback ?? const SizedBox.shrink();
    }

    if (_canUseWindowsNativeMedia) {
      return _WindowsLive2dWebViewStage(
        playerUrl: cleanUrl,
        interactive: widget.interactive,
        circular: widget.circular,
        controller: widget.controller,
        fallback: widget.fallback,
      );
    }

    if (!_canUseAndroidPlatformView) {
      return widget.fallback ?? const SizedBox.shrink();
    }

    Widget view = AndroidView(
      viewType: TavernPortraitHostChannels.live2dViewType,
      creationParams: <String, dynamic>{
        'playerUrl': cleanUrl,
        'interactive': widget.interactive,
        'circular': widget.circular,
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (int viewId) {
        final ch = MethodChannel(
          TavernPortraitHostChannels.live2dControlChannel(viewId),
        );
        ch.setMethodCallHandler((call) async {
          if (call.method == 'onLive2dEvent') {
            _handleNativeEvent(call.arguments);
          }
          return null;
        });
        _channel = ch;
      },
    );

    if (!widget.interactive) {
      view = IgnorePointer(child: view);
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.fallback != null) widget.fallback!,
        view,
      ],
    );
  }
}

/// Windows 原生 Edge WebView2 透明 Live2D 舞台视图
class _WindowsLive2dWebViewStage extends StatefulWidget {
  const _WindowsLive2dWebViewStage({
    required this.playerUrl,
    required this.interactive,
    required this.circular,
    this.controller,
    this.fallback,
  });

  final String playerUrl;
  final bool interactive;
  final bool circular;
  final TavernLive2dController? controller;
  final Widget? fallback;

  @override
  State<_WindowsLive2dWebViewStage> createState() =>
      _WindowsLive2dWebViewStageState();
}

class _WindowsLive2dWebViewStageState extends State<_WindowsLive2dWebViewStage> {
  final WebviewController _webController = WebviewController();
  StreamSubscription<dynamic>? _msgSub;
  bool _initialized = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _attachLive2dController(widget.controller);
    _initWebView();
  }

  void _attachLive2dController(TavernLive2dController? ctrl) {
    ctrl?.attach(
      onTriggerMotion: (group) {
        _postToStage({'type': 'triggerMotion', 'group': group});
      },
      onSetExpression: (name) {
        _postToStage({'type': 'setExpression', 'name': name});
      },
      onSetTransform: (scale, offsetX, offsetY) {
        _postToStage({
          'type': 'setTransform',
          'scale': scale,
          'offsetX': offsetX,
          'offsetY': offsetY,
        });
      },
      onSetInteractive: (flag) {
        _postToStage({'type': 'setInteractive', 'interactive': flag});
      },
    );
  }

  Future<void> _postToStage(Map<String, dynamic> payload) async {
    if (!_initialized || _failed) return;
    try {
      final encoded = jsonEncode(payload);
      await _webController.executeScript('window.postMessage($encoded, "*");');
    } catch (_) {}
  }

  bool _nativeCreated = false;
  bool _disposed = false;

  Future<void> _initWebView() async {
    try {
      await ensureWindowsWebView2EnvironmentReady();
      if (_disposed || !mounted) return;
      await _webController.initialize();
      _nativeCreated = true;
      if (_disposed || !mounted) {
        _disposeNativeController();
        return;
      }
      await _webController.setBackgroundColor(Colors.transparent);
      if (_disposed || !mounted) {
        _disposeNativeController();
        return;
      }
      await _webController.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      if (_disposed || !mounted) {
        _disposeNativeController();
        return;
      }
      _msgSub = _webController.webMessage.listen(_handleWebMessage);
      await _webController.loadUrl(resolveTavernMediaUrl(widget.playerUrl));
      if (_disposed || !mounted) {
        _disposeNativeController();
        return;
      }
      setState(() => _initialized = true);
    } catch (_) {
      _disposeNativeController();
      if (!_disposed && mounted) {
        setState(() => _failed = true);
      }
    }
  }

  void _disposeNativeController() {
    _msgSub?.cancel();
    _msgSub = null;
    if (_nativeCreated) {
      _nativeCreated = false;
      try {
        _webController.dispose();
      } catch (_) {}
    }
  }

  void _handleWebMessage(dynamic msg) {
    try {
      final map = msg is Map
          ? Map<String, dynamic>.from(msg)
          : (msg is String ? jsonDecode(msg) as Map<String, dynamic> : null);
      if (map == null) return;
      final type = map['type']?.toString() ?? '';
      if (type == 'ready') {
        final motions = (map['motions'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const <String>[];
        final expressions = (map['expressions'] as List?)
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
            errorMessage: map['message']?.toString() ?? 'Live2D 加载失败',
          ),
        );
      }
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant _WindowsLive2dWebViewStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.detach();
      _attachLive2dController(widget.controller);
    }
    if (oldWidget.playerUrl != widget.playerUrl && _initialized && !_failed) {
      _webController.loadUrl(resolveTavernMediaUrl(widget.playerUrl));
    }
    if (oldWidget.interactive != widget.interactive) {
      _postToStage({'type': 'setInteractive', 'interactive': widget.interactive});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    widget.controller?.detach();
    _disposeNativeController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || !_initialized) {
      return widget.fallback ?? const SizedBox.shrink();
    }
    Widget view = Webview(
      _webController,
      permissionRequested: (_, __, ___) => WebviewPermissionDecision.deny,
    );
    if (!widget.interactive) {
      view = IgnorePointer(child: view);
    }
    if (widget.circular) {
      view = ClipOval(child: view);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.fallback != null) widget.fallback!,
        view,
      ],
    );
  }
}
