import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tavern_portrait_host/tavern_portrait_host.dart';
import '../../features/characters/domain/portrait_media.dart';

bool get _canUseAndroidPlatformView =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.android &&
    !Platform.environment.containsKey('FLUTTER_TEST');

/// Android / 移动端原生静音循环 MP4 立绘视图（基于本地 tavern_portrait_host 插件）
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
    if (cleanUrl.isEmpty || !_canUseAndroidPlatformView) {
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

/// Android / 移动端原生透明 WebGL 真 Live2D Cubism（.moc3）舞台视图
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
    _attachController(widget.controller);
  }

  @override
  void didUpdateWidget(covariant PlatformLive2dView oldWidget) {
    super.didUpdateWidget(oldWidget);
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

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    _channel = null;
    widget.controller?.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cleanUrl = widget.playerUrl.trim();
    if (cleanUrl.isEmpty || !_canUseAndroidPlatformView) {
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
