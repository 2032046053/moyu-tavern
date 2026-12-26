import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tavern_portrait_host/tavern_portrait_host.dart';
import 'package:webview_windows/webview_windows.dart';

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
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
  ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta,
}) {
  if (Platform.isWindows) {
    return _WindowsPluginSandboxView(
      sandboxUrl: sandboxUrl,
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
  State<_WindowsPluginSandboxView> createState() =>
      _WindowsPluginSandboxViewState();
}

class _WindowsPluginSandboxViewState extends State<_WindowsPluginSandboxView> {
  final WebviewController _ctrl = WebviewController();
  StreamSubscription<dynamic>? _msgSub;
  Timer? _syncDebounce;
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  void _scheduleStateSynced() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 900), () {
      if (mounted) widget.onStateSynced?.call();
    });
  }

  Future<void> _init() async {
    try {
      await _ctrl.initialize();
      await _ctrl.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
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
      await _ctrl.loadUrl(widget.sandboxUrl);
      if (mounted) setState(() => _ready = true);
    } catch (e) {
      if (mounted) setState(() => _error = 'WebView2 插件沙盒初始化失败：$e');
    }
  }

  @override
  void didUpdateWidget(covariant _WindowsPluginSandboxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl) &&
        _ready) {
      unawaited(_ctrl.loadUrl(widget.sandboxUrl));
    }
  }

  @override
  void dispose() {
    _syncDebounce?.cancel();
    _msgSub?.cancel();
    if (_ready) {
      unawaited(_ctrl.dispose().catchError((_) {}));
    }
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
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 2.2),
            SizedBox(height: 10),
            Text('正在启动 SillyTavern 隔离沙盒…', style: TextStyle(fontSize: 12.5)),
          ],
        ),
      );
    }
    return RepaintBoundary(child: Webview(_ctrl));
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
