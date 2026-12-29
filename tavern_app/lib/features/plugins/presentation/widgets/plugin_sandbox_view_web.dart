import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'plugin_sandbox_view.dart'
    show PluginFloatingBallMeta, isSameSandboxTargetUrl;

int _nextSandboxViewId = 0;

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
  return _WebPluginSandboxIframe(
    sandboxUrl: sandboxUrl,
    chatRevision: chatRevision,
    activePresetId: activePresetId,
    onStateSynced: onStateSynced,
    onSlashCommand: onSlashCommand,
    onChatMutated: onChatMutated,
    onPresetChanged: onPresetChanged,
    onFloatingBallMeta: onFloatingBallMeta,
  );
}

class _WebPluginSandboxIframe extends StatefulWidget {
  const _WebPluginSandboxIframe({
    required this.sandboxUrl,
    this.chatRevision = 0,
    this.activePresetId = '',
    this.onStateSynced,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
    this.onFloatingBallMeta,
  });

  final String sandboxUrl;
  final int chatRevision;
  final String activePresetId;
  final VoidCallback? onStateSynced;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;
  final ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta;

  @override
  State<_WebPluginSandboxIframe> createState() =>
      _WebPluginSandboxIframeState();
}

class _WebPluginSandboxIframeState extends State<_WebPluginSandboxIframe> {
  late final String _viewType;
  web.HTMLIFrameElement? _iframe;
  StreamSubscription<web.MessageEvent>? _msgSub;
  Timer? _syncDebounce;

  void _scheduleStateSynced() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 900), () {
      if (mounted) widget.onStateSynced?.call();
    });
  }

  @override
  void initState() {
    super.initState();
    _viewType = 'moyu-plugin-sandbox-${++_nextSandboxViewId}';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) {
      final frame = web.HTMLIFrameElement()
        ..src = widget.sandboxUrl
        ..style.border = 'none'
        ..style.width = '100%'
        ..style.height = '100%'
        ..setAttribute(
          'sandbox',
          'allow-scripts allow-forms allow-same-origin',
        );
      _iframe = frame;
      return frame;
    });
    _msgSub = web.EventStreamProviders.messageEvent
        .forTarget(web.window)
        .listen((ev) {
      try {
        // 严格校验消息来源归属当前 iframe，防止多插件保活池中事件被重复触发 N 次（如 /send 连发）
        final frameWin = _iframe?.contentWindow;
        if (frameWin == null || ev.source != frameWin) return;
        final raw = ev.data.dartify();
        if (raw is! String) return;
        final parsed = jsonDecode(raw);
        if (parsed is! Map || parsed['source'] != 'moyu_plugin_sandbox') return;
        final type = parsed['type']?.toString() ?? '';
        final payload = parsed['payload'];
        switch (type) {
          case 'state_synced':
            _scheduleStateSynced();
            break;
          case 'slash_command':
            final cmd =
                payload is Map ? (payload['command']?.toString() ?? '') : '';
            if (cmd.trim().isNotEmpty) {
              widget.onSlashCommand?.call(cmd.trim());
            }
            break;
          case 'chat_mutated':
            widget.onChatMutated?.call();
            break;
          case 'preset_changed':
            widget.onPresetChanged?.call();
            break;
          case 'floating_ball_meta':
            if (payload is Map && widget.onFloatingBallMeta != null) {
              final metaMap = Map<String, dynamic>.from(payload);
              if ((metaMap['pluginId'] ?? '').toString().trim().isEmpty) {
                metaMap['pluginId'] = (parsed['pluginId'] ?? '').toString();
              }
              final meta = PluginFloatingBallMeta.fromJson(metaMap);
              if (meta.pluginId.isNotEmpty) {
                widget.onFloatingBallMeta!(meta);
              }
            }
            break;
          case 'llm_generate_raw':
            final reqId =
                payload is Map ? (payload['requestId']?.toString() ?? '') : '';
            if (reqId.isNotEmpty) {
              _postHostMap(<String, dynamic>{
                'type': 'llm_generate_raw_result',
                'requestId': reqId,
                'fallbackToServer': true,
              });
            }
            break;
          default:
            break;
        }
      } catch (_) {}
    });
  }

  void _postHostMap(Map<String, dynamic> data) {
    final win = _iframe?.contentWindow;
    if (win == null) return;
    try {
      final msg = jsonEncode(<String, dynamic>{
        'source': 'moyu_host',
        ...data,
      });
      win.postMessage(msg.toJS, '*'.toJS);
    } catch (_) {}
  }

  void _postHostEvent(String type) {
    _postHostMap(<String, dynamic>{'type': type});
  }

  @override
  void didUpdateWidget(covariant _WebPluginSandboxIframe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl) &&
        _iframe != null) {
      _iframe!.src = widget.sandboxUrl;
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
    _syncDebounce?.cancel();
    _msgSub?.cancel();
    _iframe = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(child: HtmlElementView(viewType: _viewType));
  }
}
