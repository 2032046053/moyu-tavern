import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tavern_portrait_host/tavern_portrait_host.dart';
import 'package:webview_windows/webview_windows.dart';

import '../../../../core/platform/windows_webview_env.dart';
import 'plugin_sandbox_view.dart'
    show PluginFloatingBallMeta, isSameSandboxTargetUrl;

void _dispatchSandboxBridgeMessage(
  dynamic raw, {
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
  ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta,
}) {
  try {
    final parsed = raw is String ? jsonDecode(raw) : raw;
    if (parsed is! Map || parsed['source'] != 'moyu_plugin_sandbox') return;
    final type = parsed['type']?.toString() ?? '';
    final payload = parsed['payload'];
    switch (type) {
      case 'state_synced':
        onStateSynced?.call();
        break;
      case 'slash_command':
        final cmd = payload is Map ? (payload['command']?.toString() ?? '') : '';
        if (cmd.trim().isNotEmpty) {
          onSlashCommand?.call(cmd.trim());
        }
        break;
      case 'chat_mutated':
        onChatMutated?.call();
        break;
      case 'preset_changed':
        onPresetChanged?.call();
        break;
      case 'floating_ball_meta':
        if (payload is Map && onFloatingBallMeta != null) {
          final metaMap = Map<String, dynamic>.from(payload);
          if ((metaMap['pluginId'] ?? '').toString().trim().isEmpty) {
            metaMap['pluginId'] = (parsed['pluginId'] ?? '').toString();
          }
          final meta = PluginFloatingBallMeta.fromJson(metaMap);
          if (meta.pluginId.isNotEmpty) {
            onFloatingBallMeta(meta);
          }
        }
        break;
      default:
        break;
    }
  } catch (_) {}
}

Widget buildPluginSandboxView({
  required String sandboxUrl,
  bool isVisible = true,
  int chatRevision = 0,
  String activePresetId = '',
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
  ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta,
}) {
  if (Platform.isWindows) {
    return _WindowsPluginSandboxView(
      sandboxUrl: sandboxUrl,
      isVisible: isVisible,
      chatRevision: chatRevision,
      activePresetId: activePresetId,
      onStateSynced: onStateSynced,
      onSlashCommand: onSlashCommand,
      onChatMutated: onChatMutated,
      onPresetChanged: onPresetChanged,
      onFloatingBallMeta: onFloatingBallMeta,
    );
  }
  if (Platform.isAndroid) {
    return _AndroidPluginSandboxView(
      sandboxUrl: sandboxUrl,
      onStateSynced: onStateSynced,
      onSlashCommand: onSlashCommand,
      onChatMutated: onChatMutated,
      onPresetChanged: onPresetChanged,
      onFloatingBallMeta: onFloatingBallMeta,
    );
  }
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Text(
        '当前平台暂不支持嵌入式 JS 沙盒面板，可使用「规则与钩子配置」管理该插件。',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: Colors.grey.shade400),
      ),
    ),
  );
}

class _WindowsPluginSandboxView extends StatefulWidget {
  const _WindowsPluginSandboxView({
    required this.sandboxUrl,
    this.isVisible = true,
    this.chatRevision = 0,
    this.activePresetId = '',
    this.onStateSynced,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
    this.onFloatingBallMeta,
  });

  final String sandboxUrl;
  final bool isVisible;
  final int chatRevision;
  final String activePresetId;
  final VoidCallback? onStateSynced;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;
  final ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta;

  @override
  State<_WindowsPluginSandboxView> createState() =>
      _WindowsPluginSandboxViewState();
}

class _WindowsPluginSandboxViewState extends State<_WindowsPluginSandboxView> {
  final WebviewController _ctrl = WebviewController();
  StreamSubscription<dynamic>? _msgSub;
  StreamSubscription<LoadingState>? _loadingSub;
  Timer? _syncDebounce;
  Timer? _revealTimer;
  bool _nativeCreated = false;
  bool _ready = false;
  bool _pageLoaded = false;
  bool _disposed = false;
  String? _error;

  bool get _isDarkTheme =>
      Uri.tryParse(widget.sandboxUrl)?.queryParameters['theme'] != 'light';

  Color get _surfaceBg =>
      _isDarkTheme ? const Color(0xFF12151F) : const Color(0xFFF6F7FB);

  @override
  void initState() {
    super.initState();
    _init();
  }

  void _scheduleStateSynced() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 900), () {
      if (mounted && !_disposed) widget.onStateSynced?.call();
    });
  }

  void _syncFpsLimit() {
    if (!_nativeCreated || _disposed) return;
    // 收起/后台保活时降为 2fps 极低能耗，展开瞬间恢复无上限原生刷新率实现 0ms 秒开
    unawaited(
      _ctrl.setFpsLimit(widget.isVisible ? 0 : 2).catchError((_) {}),
    );
  }

  void _forwardWheelScroll(Offset localPos, Offset scrollDelta) {
    if (!_nativeCreated || !_ready || _disposed) return;
    if (scrollDelta.dx == 0 && scrollDelta.dy == 0) return;
    // 将精确鼠标局部坐标 (x, y) 透传给沙盒内滚动引擎，彻底修复 webview_windows 把滚轮坐标硬编码为 (0, 0) 导致内层面板无法滚轮滚动的问题
    final payload = jsonEncode(<String, dynamic>{
      'source': 'moyu_host',
      'type': 'wheel_scroll',
      'x': localPos.dx,
      'y': localPos.dy,
      'dx': scrollDelta.dx,
      'dy': scrollDelta.dy,
    });
    unawaited(_ctrl.postWebMessage(payload).catchError((_) {}));
  }

  void _disposeNative() {
    _loadingSub?.cancel();
    _loadingSub = null;
    _msgSub?.cancel();
    _msgSub = null;
    if (_nativeCreated) {
      _nativeCreated = false;
      unawaited(_ctrl.dispose().catchError((_) {}));
    }
  }

  Future<void> _init() async {
    try {
      await ensureWindowsWebView2EnvironmentReady();
      if (_disposed || !mounted) return;
      await _ctrl.initialize();
      _nativeCreated = true;
      if (_disposed || !mounted) {
        _disposeNative();
        return;
      }
      await _ctrl.setBackgroundColor(_surfaceBg);
      await _ctrl.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      _syncFpsLimit();
      _msgSub = _ctrl.webMessage.listen((raw) {
        _dispatchSandboxBridgeMessage(
          raw,
          onStateSynced: _scheduleStateSynced,
          onSlashCommand: widget.onSlashCommand,
          onChatMutated: widget.onChatMutated,
          onPresetChanged: widget.onPresetChanged,
          onFloatingBallMeta: widget.onFloatingBallMeta,
        );
      });
      _loadingSub = _ctrl.loadingState.listen((st) {
        if (!mounted || _disposed) return;
        if (st == LoadingState.navigationCompleted && !_pageLoaded) {
          _revealTimer?.cancel();
          setState(() => _pageLoaded = true);
        }
      });
      if (mounted && !_disposed) {
        setState(() => _ready = true);
      }
      _revealTimer = Timer(const Duration(milliseconds: 420), () {
        if (mounted && !_disposed && !_pageLoaded) {
          setState(() => _pageLoaded = true);
        }
      });
      await _ctrl.loadUrl(widget.sandboxUrl);
    } catch (e) {
      _disposeNative();
      if (mounted && !_disposed) {
        setState(() => _error = 'WebView2 插件沙盒初始化失败：$e');
      }
    }
  }

  void _postHostEvent(String type) {
    if (!_nativeCreated || !_ready || _disposed) return;
    final payload = jsonEncode(<String, dynamic>{
      'source': 'moyu_host',
      'type': type,
    });
    unawaited(_ctrl.postWebMessage(payload).catchError((_) {}));
  }

  @override
  void didUpdateWidget(covariant _WindowsPluginSandboxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isVisible != widget.isVisible) {
      _syncFpsLimit();
    }
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl) &&
        _ready &&
        !_disposed) {
      unawaited(_ctrl.setBackgroundColor(_surfaceBg).catchError((_) {}));
      unawaited(_ctrl.loadUrl(widget.sandboxUrl).catchError((_) {}));
      return;
    }
    if (oldWidget.chatRevision != widget.chatRevision &&
        widget.chatRevision > 0) {
      _postHostEvent('chat_updated');
    }
    if (oldWidget.activePresetId != widget.activePresetId &&
        widget.activePresetId.isNotEmpty) {
      _postHostEvent('preset_changed');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _syncDebounce?.cancel();
    _revealTimer?.cancel();
    _disposeNative();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    if (!_ready) {
      return ColoredBox(
        color: _surfaceBg,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
              SizedBox(height: 10),
              Text('正在启动 SillyTavern 隔离沙盒…', style: TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
      );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: (signal) {
        if (signal is PointerScrollEvent) {
          _forwardWheelScroll(signal.localPosition, signal.scrollDelta);
        }
      },
      onPointerPanZoomUpdate: (event) {
        if (event.panDelta != Offset.zero) {
          _forwardWheelScroll(
            event.localPosition,
            Offset(-event.panDelta.dx, -event.panDelta.dy),
          );
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: _surfaceBg),
          AnimatedOpacity(
            opacity: _pageLoaded ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            child: RepaintBoundary(
              child: Webview(
                _ctrl,
                scaleFactor: dpr,
                permissionRequested: (_, kind, __) =>
                    kind == WebviewPermissionKind.clipboardRead
                        ? WebviewPermissionDecision.allow
                        : WebviewPermissionDecision.deny,
              ),
            ),
          ),
          if (!_pageLoaded)
            const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            ),
        ],
      ),
    );
  }
}

class _AndroidPluginSandboxView extends StatefulWidget {
  const _AndroidPluginSandboxView({
    required this.sandboxUrl,
    this.onStateSynced,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
    this.onFloatingBallMeta,
  });

  final String sandboxUrl;
  final VoidCallback? onStateSynced;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;
  final ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta;

  @override
  State<_AndroidPluginSandboxView> createState() =>
      _AndroidPluginSandboxViewState();
}

class _AndroidPluginSandboxViewState extends State<_AndroidPluginSandboxView> {
  MethodChannel? _channel;
  Timer? _syncDebounce;

  void _scheduleStateSynced() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 650), () {
      if (mounted) widget.onStateSynced?.call();
    });
  }

  @override
  void didUpdateWidget(covariant _AndroidPluginSandboxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl)) {
      _channel?.invokeMethod('loadUrl', {'url': widget.sandboxUrl});
    }
  }

  @override
  void dispose() {
    _syncDebounce?.cancel();
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AndroidView(
      viewType: TavernPortraitHostChannels.pluginSandboxViewType,
      creationParams: {'url': widget.sandboxUrl},
      creationParamsCodec: const StandardMessageCodec(),
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
      },
      onPlatformViewCreated: (viewId) {
        final ch = MethodChannel(
          TavernPortraitHostChannels.pluginSandboxChannel(viewId),
        );
        ch.setMethodCallHandler((call) async {
          if (call.method == 'sandboxMessage' && call.arguments is String) {
            _dispatchSandboxBridgeMessage(
              call.arguments as String,
              onStateSynced: _scheduleStateSynced,
              onSlashCommand: widget.onSlashCommand,
              onChatMutated: widget.onChatMutated,
              onPresetChanged: widget.onPresetChanged,
              onFloatingBallMeta: widget.onFloatingBallMeta,
            );
          }
          return null;
        });
        _channel = ch;
      },
    );
  }
}
