import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'plugin_sandbox_view.dart'
    show
        PluginFloatingBallMeta,
        PluginSandboxController,
        isSameSandboxTargetUrl;

int _nextSandboxViewId = 0;

Widget buildPluginSandboxView({
  required String sandboxUrl,
  bool isVisible = true,
  int chatRevision = 0,
  String activePresetId = '',
  PluginSandboxController? controller,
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
    controller: controller,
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
    this.controller,
    this.onStateSynced,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
    this.onFloatingBallMeta,
  });

  final String sandboxUrl;
  final int chatRevision;
  final String activePresetId;
  final PluginSandboxController? controller;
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
  final List<Map<String, dynamic>> _pendingHostMsgs = <Map<String, dynamic>>[];
  web.HTMLIFrameElement? _iframe;
  StreamSubscription<web.MessageEvent>? _msgSub;
  StreamSubscription<web.Event>? _loadSub;
  StreamSubscription<Map<String, dynamic>>? _hostCmdSub;
  Timer? _syncDebounce;
  Timer? _revealFallbackTimer;
  Timer? _loadRevealTimer;
  bool _contentReady = false;

  bool get _isDarkTheme =>
      Uri.tryParse(widget.sandboxUrl)?.queryParameters['theme'] != 'light';

  Color get _surfaceBg =>
      _isDarkTheme ? const Color(0xFF12151F) : const Color(0xFFF6F7FB);

  void _scheduleStateSynced() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 900), () {
      if (mounted) widget.onStateSynced?.call();
    });
  }

  void _flushPendingHostMsgs() {
    final win = _iframe?.contentWindow;
    if (win == null || !_contentReady || _pendingHostMsgs.isEmpty) return;
    final batch = List<Map<String, dynamic>>.from(_pendingHostMsgs);
    _pendingHostMsgs.clear();
    for (final m in batch) {
      try {
        final msg = jsonEncode(<String, dynamic>{
          'source': 'moyu_host',
          ...m,
        });
        win.postMessage(msg.toJS, '*'.toJS);
      } catch (_) {}
    }
  }

  void _markReady() {
    _revealFallbackTimer?.cancel();
    _loadRevealTimer?.cancel();
    if (!_contentReady && mounted) {
      setState(() => _contentReady = true);
    }
    _flushPendingHostMsgs();
  }

  void _armRevealFallback() {
    _revealFallbackTimer?.cancel();
    _loadRevealTimer?.cancel();
    _revealFallbackTimer = Timer(const Duration(milliseconds: 2200), _markReady);
  }

  void _bindHostController(PluginSandboxController? ctrl) {
    _hostCmdSub?.cancel();
    _hostCmdSub = ctrl?.messages.listen(_postHostMap);
    if (ctrl != null) {
      for (final m in ctrl.takePending()) {
        _postHostMap(m);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _viewType = 'moyu-plugin-sandbox-${++_nextSandboxViewId}';
    _bindHostController(widget.controller);
    _armRevealFallback();
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) {
      final frame = web.HTMLIFrameElement()
        ..src = widget.sandboxUrl
        ..style.border = 'none'
        ..style.width = '100%'
        ..style.height = '100%'
        ..style.backgroundColor = _isDarkTheme ? '#12151f' : '#f6f7fb'
        ..setAttribute(
          'sandbox',
          'allow-scripts allow-forms allow-same-origin',
        );
      _loadSub?.cancel();
      _loadSub = web.EventStreamProviders.loadEvent.forTarget(frame).listen((_) {
        // iframe 文档已就绪（内联骨架会接管后续短瞬过渡），平滑撤掉外层占位避免黑屏
        _loadRevealTimer?.cancel();
        _loadRevealTimer = Timer(const Duration(milliseconds: 120), _markReady);
      });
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
          case 'sandbox_ui_ready':
            _markReady();
            break;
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
    if (win == null || !_contentReady) {
      if (_pendingHostMsgs.length >= 16) _pendingHostMsgs.removeAt(0);
      _pendingHostMsgs.add(Map<String, dynamic>.from(data));
      return;
    }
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
    if (oldWidget.controller != widget.controller) {
      _bindHostController(widget.controller);
    }
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl) &&
        _iframe != null) {
      if (_contentReady) {
        setState(() => _contentReady = false);
      }
      _armRevealFallback();
      _iframe!.style.backgroundColor = _isDarkTheme ? '#12151f' : '#f6f7fb';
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
    _revealFallbackTimer?.cancel();
    _loadRevealTimer?.cancel();
    _loadSub?.cancel();
    _hostCmdSub?.cancel();
    _msgSub?.cancel();
    _pendingHostMsgs.clear();
    _iframe = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textColor = _isDarkTheme
        ? const Color(0xFFE8ECF5).withValues(alpha: 0.78)
        : const Color(0xFF1F2430).withValues(alpha: 0.72);
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: _surfaceBg),
        RepaintBoundary(child: HtmlElementView(viewType: _viewType)),
        IgnorePointer(
          ignoring: _contentReady,
          child: AnimatedOpacity(
            opacity: _contentReady ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: ColoredBox(
              color: _surfaceBg,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Color(0xFFFB7299),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '正在加载插件面板…',
                      style: TextStyle(fontSize: 12.2, color: textColor),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
