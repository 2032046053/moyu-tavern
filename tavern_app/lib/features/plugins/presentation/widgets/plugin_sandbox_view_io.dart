import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tavern_portrait_host/tavern_portrait_host.dart';
import 'package:webview_windows/webview_windows.dart';

import '../../../../core/platform/local_subscription_service.dart';
import '../../../../core/platform/windows_webview_env.dart';
import 'plugin_sandbox_view.dart'
    show
        PluginFloatingBallMeta,
        PluginSandboxController,
        isSameSandboxTargetUrl;

final RegExp _sandboxThinkBlockRe = RegExp(
  r'<(think|thinking|thought|reasoning)\b[^>]*>[\s\S]*?</\1>\s*',
  caseSensitive: false,
);
final RegExp _sandboxUnclosedThinkRe = RegExp(
  r'<(?:think|thinking|thought|reasoning)\b[^>]*>[\s\S]*$',
  caseSensitive: false,
);

String _stripSandboxThinking(String raw) {
  if (raw.isEmpty) return raw;
  final low = raw.toLowerCase();
  if (!low.contains('<think') &&
      !low.contains('<thought') &&
      !low.contains('<reasoning')) {
    return raw;
  }
  var cleaned = raw.replaceAll(_sandboxThinkBlockRe, '');
  final cleanedLow = cleaned.toLowerCase();
  if (cleanedLow.contains('<think') ||
      cleanedLow.contains('<thought') ||
      cleanedLow.contains('<reasoning')) {
    final before = cleaned.replaceAll(_sandboxUnclosedThinkRe, '').trim();
    if (before.isNotEmpty) cleaned = before;
  }
  return cleaned.trim().isNotEmpty ? cleaned.trim() : raw.trim();
}

@visibleForTesting
String stripPluginSandboxThinkingForTest(String raw) =>
    _stripSandboxThinking(raw);

@visibleForTesting
void dispatchSandboxBridgeMessageForTest(
  dynamic raw, {
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
  ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta,
  ValueChanged<Map<String, dynamic>>? onLocalLlmGenerateRaw,
}) =>
    _dispatchSandboxBridgeMessage(
      raw,
      onStateSynced: onStateSynced,
      onSlashCommand: onSlashCommand,
      onChatMutated: onChatMutated,
      onPresetChanged: onPresetChanged,
      onFloatingBallMeta: onFloatingBallMeta,
      onLocalLlmGenerateRaw: onLocalLlmGenerateRaw,
    );

void _dispatchSandboxBridgeMessage(
  dynamic raw, {
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
  ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta,
  ValueChanged<Map<String, dynamic>>? onLocalLlmGenerateRaw,
  VoidCallback? onSandboxUiReady,
}) {
  try {
    final parsed = raw is String ? jsonDecode(raw) : raw;
    if (parsed is! Map || parsed['source'] != 'moyu_plugin_sandbox') return;
    final type = parsed['type']?.toString() ?? '';
    final payload = parsed['payload'];
    switch (type) {
      case 'sandbox_ui_ready':
        onSandboxUiReady?.call();
        break;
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
      case 'llm_generate_raw':
        if (payload is Map && onLocalLlmGenerateRaw != null) {
          onLocalLlmGenerateRaw(Map<String, dynamic>.from(payload));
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
  PluginSandboxController? controller,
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
      controller: controller,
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
    this.controller,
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
  final PluginSandboxController? controller;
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
  final List<Map<String, dynamic>> _pendingHostMsgs = <Map<String, dynamic>>[];
  StreamSubscription<dynamic>? _msgSub;
  StreamSubscription<LoadingState>? _loadingSub;
  StreamSubscription<Map<String, dynamic>>? _hostCmdSub;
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

  void _attachHostController(PluginSandboxController? ctrl) {
    _hostCmdSub?.cancel();
    _hostCmdSub = ctrl?.messages.listen(_postHostMap);
    if (ctrl != null) {
      for (final m in ctrl.takePending()) {
        _postHostMap(m);
      }
    }
  }

  void _flushPendingHostMsgs() {
    if (!_nativeCreated || !_ready || !_pageLoaded || _disposed) return;
    if (_pendingHostMsgs.isEmpty) return;
    final batch = List<Map<String, dynamic>>.from(_pendingHostMsgs);
    _pendingHostMsgs.clear();
    for (final m in batch) {
      final payload = jsonEncode(<String, dynamic>{
        'source': 'moyu_host',
        ...m,
      });
      unawaited(_ctrl.postWebMessage(payload).catchError((_) {}));
    }
  }

  @override
  void initState() {
    super.initState();
    _attachHostController(widget.controller);
    LocalSubscriptionManager.instance.stateNotifier
        .addListener(_syncLocalLlmStatusToSandbox);
    _init();
  }

  void _postHostMap(Map<String, dynamic> data) {
    if (_disposed) return;
    if (!_nativeCreated || !_ready || !_pageLoaded) {
      if (_pendingHostMsgs.length >= 16) _pendingHostMsgs.removeAt(0);
      _pendingHostMsgs.add(Map<String, dynamic>.from(data));
      return;
    }
    final payload = jsonEncode(<String, dynamic>{
      'source': 'moyu_host',
      ...data,
    });
    unawaited(_ctrl.postWebMessage(payload).catchError((_) {}));
  }

  void _syncLocalLlmStatusToSandbox() {
    if (!_nativeCreated || !_ready || _disposed) return;
    final st = LocalSubscriptionManager.instance.state;
    _postHostMap(<String, dynamic>{
      'type': 'local_llm_status',
      'active': st.isActive,
      'modelName': st.activeModelName,
    });
  }

  Future<void> _handleLocalLlmGenerateRaw(Map<String, dynamic> payload) async {
    final requestId = (payload['requestId'] ?? '').toString().trim();
    if (requestId.isEmpty || _disposed) return;
    final st = LocalSubscriptionManager.instance.state;
    if (!st.isActive) {
      _postHostMap(<String, dynamic>{
        'type': 'llm_generate_raw_result',
        'requestId': requestId,
        'fallbackToServer': true,
      });
      return;
    }
    final rawMsgs = payload['messages'];
    final messages = <Map<String, String>>[];
    if (rawMsgs is List) {
      for (final item in rawMsgs) {
        if (item is Map) {
          final role = (item['role'] ?? 'user').toString().trim();
          final content = (item['content'] ?? '').toString().trim();
          if (content.isNotEmpty) {
            messages.add(<String, String>{
              'role': role.isEmpty ? 'user' : role,
              'content': content,
            });
          }
        }
      }
    }
    if (messages.isEmpty) {
      _postHostMap(<String, dynamic>{
        'type': 'llm_generate_raw_result',
        'requestId': requestId,
        'ok': false,
        'error': '缺少有效的提示词内容',
      });
      return;
    }
    final stripThinking = payload['stripThinking'] != false;
    try {
      final buf = StringBuffer();
      await for (final ev
          in LocalSubscriptionManager.instance.streamCompletion(messages)) {
        if (_disposed) return;
        final delta = ev.textDelta ?? '';
        if (delta.isNotEmpty) buf.write(delta);
        if (ev.done) break;
      }
      final rawOut = buf.toString();
      final content = stripThinking ? _stripSandboxThinking(rawOut) : rawOut;
      _postHostMap(<String, dynamic>{
        'type': 'llm_generate_raw_result',
        'requestId': requestId,
        'ok': true,
        'content': content,
        'model': st.activeModelName,
      });
    } catch (e) {
      final errStr = e.toString();
      final errLow = errStr.toLowerCase();
      final shouldFallback = !LocalSubscriptionManager.instance.state.isActive ||
          errLow.contains('not connected') ||
          errLow.contains('未连接') ||
          errLow.contains('未激活') ||
          errLow.contains('未登录');
      if (shouldFallback) {
        _postHostMap(<String, dynamic>{
          'type': 'llm_generate_raw_result',
          'requestId': requestId,
          'fallbackToServer': true,
        });
      } else {
        _postHostMap(<String, dynamic>{
          'type': 'llm_generate_raw_result',
          'requestId': requestId,
          'ok': false,
          'error': '本机订阅主连接调用失败：$errStr',
        });
      }
    }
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
          onLocalLlmGenerateRaw: (req) =>
              unawaited(_handleLocalLlmGenerateRaw(req)),
          onSandboxUiReady: () {
            if (!_pageLoaded && mounted && !_disposed) {
              _revealTimer?.cancel();
              setState(() => _pageLoaded = true);
            }
            _flushPendingHostMsgs();
          },
        );
      });
      _loadingSub = _ctrl.loadingState.listen((st) {
        if (!mounted || _disposed) return;
        if (st == LoadingState.navigationCompleted) {
          if (!_pageLoaded) {
            _revealTimer?.cancel();
            setState(() => _pageLoaded = true);
          }
          _syncLocalLlmStatusToSandbox();
          _flushPendingHostMsgs();
        }
      });
      if (mounted && !_disposed) {
        setState(() => _ready = true);
      }
      _revealTimer = Timer(const Duration(milliseconds: 420), () {
        if (mounted && !_disposed && !_pageLoaded) {
          setState(() => _pageLoaded = true);
          _flushPendingHostMsgs();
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
    if (oldWidget.controller != widget.controller) {
      _attachHostController(widget.controller);
    }
    if (oldWidget.isVisible != widget.isVisible) {
      _syncFpsLimit();
    }
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl) &&
        _ready &&
        !_disposed) {
      if (_pageLoaded) {
        setState(() => _pageLoaded = false);
      }
      _revealTimer?.cancel();
      _revealTimer = Timer(const Duration(milliseconds: 420), () {
        if (mounted && !_disposed && !_pageLoaded) {
          setState(() => _pageLoaded = true);
          _flushPendingHostMsgs();
        }
      });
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
    LocalSubscriptionManager.instance.stateNotifier
        .removeListener(_syncLocalLlmStatusToSandbox);
    _syncDebounce?.cancel();
    _revealTimer?.cancel();
    _hostCmdSub?.cancel();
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
  State<_AndroidPluginSandboxView> createState() =>
      _AndroidPluginSandboxViewState();
}

class _AndroidPluginSandboxViewState extends State<_AndroidPluginSandboxView> {
  final List<Map<String, dynamic>> _pendingHostMsgs = <Map<String, dynamic>>[];
  MethodChannel? _channel;
  StreamSubscription<Map<String, dynamic>>? _hostCmdSub;
  Timer? _syncDebounce;
  Timer? _revealTimer;
  bool _contentReady = false;

  bool get _isDarkTheme =>
      Uri.tryParse(widget.sandboxUrl)?.queryParameters['theme'] != 'light';

  Color get _surfaceBg =>
      _isDarkTheme ? const Color(0xFF12151F) : const Color(0xFFF6F7FB);

  void _attachHostController(PluginSandboxController? ctrl) {
    _hostCmdSub?.cancel();
    _hostCmdSub = ctrl?.messages.listen(_postHostMap);
    if (ctrl != null) {
      for (final m in ctrl.takePending()) {
        _postHostMap(m);
      }
    }
  }

  void _flushPendingHostMsgs() {
    final ch = _channel;
    if (ch == null || !_contentReady || _pendingHostMsgs.isEmpty) return;
    final batch = List<Map<String, dynamic>>.from(_pendingHostMsgs);
    _pendingHostMsgs.clear();
    for (final m in batch) {
      final payload = jsonEncode(<String, dynamic>{
        'source': 'moyu_host',
        ...m,
      });
      unawaited(
        ch.invokeMethod('postHostMessage', <String, dynamic>{
          'payload': payload,
        }).catchError((_) {}),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _attachHostController(widget.controller);
    _revealTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted && !_contentReady) {
        setState(() => _contentReady = true);
        _flushPendingHostMsgs();
      }
    });
  }

  void _scheduleStateSynced() {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 650), () {
      if (mounted) widget.onStateSynced?.call();
    });
  }

  void _postHostMap(Map<String, dynamic> data) {
    final ch = _channel;
    if (ch == null || !_contentReady) {
      if (_pendingHostMsgs.length >= 16) _pendingHostMsgs.removeAt(0);
      _pendingHostMsgs.add(Map<String, dynamic>.from(data));
      return;
    }
    final payload = jsonEncode(<String, dynamic>{
      'source': 'moyu_host',
      ...data,
    });
    unawaited(
      ch.invokeMethod('postHostMessage', <String, dynamic>{
        'payload': payload,
      }).catchError((_) {}),
    );
  }

  void _postHostEvent(String type) {
    _postHostMap(<String, dynamic>{'type': type});
  }

  @override
  void didUpdateWidget(covariant _AndroidPluginSandboxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _attachHostController(widget.controller);
    }
    if (!isSameSandboxTargetUrl(oldWidget.sandboxUrl, widget.sandboxUrl)) {
      if (_contentReady) setState(() => _contentReady = false);
      _revealTimer?.cancel();
      _revealTimer = Timer(const Duration(milliseconds: 1600), () {
        if (mounted && !_contentReady) {
          setState(() => _contentReady = true);
          _flushPendingHostMsgs();
        }
      });
      _channel?.invokeMethod('loadUrl', {'url': widget.sandboxUrl});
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
    _revealTimer?.cancel();
    _hostCmdSub?.cancel();
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: _surfaceBg),
        AndroidView(
          viewType: TavernPortraitHostChannels.pluginSandboxViewType,
          creationParams: {'url': widget.sandboxUrl},
          creationParamsCodec: const StandardMessageCodec(),
          gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
            Factory<OneSequenceGestureRecognizer>(
              () => EagerGestureRecognizer(),
            ),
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
                  onSandboxUiReady: () {
                    _revealTimer?.cancel();
                    if (mounted && !_contentReady) {
                      setState(() => _contentReady = true);
                    }
                    _flushPendingHostMsgs();
                  },
                  onLocalLlmGenerateRaw: (payload) {
                    final reqId = (payload['requestId'] ?? '').toString().trim();
                    if (reqId.isNotEmpty) {
                      _postHostMap(<String, dynamic>{
                        'type': 'llm_generate_raw_result',
                        'requestId': reqId,
                        'fallbackToServer': true,
                      });
                    }
                  },
                );
              }
              return null;
            });
            _channel = ch;
            _flushPendingHostMsgs();
          },
        ),
        IgnorePointer(
          ignoring: _contentReady,
          child: AnimatedOpacity(
            opacity: _contentReady ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 160),
            child: ColoredBox(
              color: _surfaceBg,
              child: const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: Color(0xFFFB7299),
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
