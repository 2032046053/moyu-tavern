import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

const MethodChannel _desktopWindowChannel =
    MethodChannel('icu.moyubooks.tavern/desktop_window');

bool get isWindowsDesktopApp =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

final ValueNotifier<bool> desktopFullscreenNotifier = ValueNotifier<bool>(false);
final ValueNotifier<bool> desktopMaximizedNotifier = ValueNotifier<bool>(false);
final ValueNotifier<bool> desktopAlwaysOnTopNotifier =
    ValueNotifier<bool>(false);
final ValueNotifier<bool> desktopCommandPaletteOpenNotifier =
    ValueNotifier<bool>(false);
final ValueNotifier<bool> desktopHiddenInTrayNotifier =
    ValueNotifier<bool>(false);

/// 原生 Win32 拖拽本地文件落到窗口时的广播路径流（Windows 桌面端专属）
final StreamController<List<String>> _desktopDroppedFilesController =
    StreamController<List<String>>.broadcast();
Stream<List<String>> get desktopDroppedFilesStream =>
    _desktopDroppedFilesController.stream;

/// 老板键瞬间隐身时的音频紧急静音回调（由 TTS 服务注册）
VoidCallback? desktopMuteAudioOnBossKey;

/// 可选的 ESC 键拦截器（返回 true 表示已被最上层视图/纯享模式消费，不再同步退出全屏）。
bool Function()? desktopEscapeInterceptor;

/// 桌面窗口是否正处于缩放/最大化/还原过渡中（含 Win32 实时拖边与指标变化 150ms 防抖窗口）。
/// 活跃期间自动启用 GPU 轻量直通（跳过离屏 BackdropFilter 重建、暂停装饰粒子动画、
/// 布局宽度 1:1 零延迟跟手），消除拉伸掉帧卡顿与橡胶滞后动画。
final ValueNotifier<bool> desktopResizingNotifier = ValueNotifier<bool>(false);

/// 仅在 Win32 原生边框拖拽缩放（WM_SIZING -> WM_EXITSIZEMOVE）期间为 true，
/// 用于暂停后台循环 MP4 视频帧上传，将 GPU 带宽 100% 让给窗口缩放合成。
final ValueNotifier<bool> desktopLiveDragResizingNotifier =
    ValueNotifier<bool>(false);

bool _nativeLiveResizing = false;
bool _metricsResizing = false;
Timer? _resizeSettleTimer;
int? _lastSyncedHostBgArgb;

bool get _isInDesktopWindowWidgetTest =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

void _recomputeDesktopResizingState() {
  final nextLive = _nativeLiveResizing;
  if (desktopLiveDragResizingNotifier.value != nextLive) {
    desktopLiveDragResizingNotifier.value = nextLive;
  }
  final nextResizing = _nativeLiveResizing || _metricsResizing;
  if (desktopResizingNotifier.value != nextResizing) {
    desktopResizingNotifier.value = nextResizing;
  }
}

void _setNativeLiveResizing(bool resizing) {
  if (_nativeLiveResizing == resizing) return;
  _nativeLiveResizing = resizing;
  if (!resizing) {
    // 拖拽松手后短暂保持 90ms 防抖过渡，让最终一帧稳定落地后再无感恢复离屏毛玻璃
    _scheduleResizeSettle(const Duration(milliseconds: 90));
  }
  _recomputeDesktopResizingState();
}

void _scheduleResizeSettle(Duration delay) {
  _resizeSettleTimer?.cancel();
  _metricsResizing = true;
  _recomputeDesktopResizingState();
  _resizeSettleTimer = Timer(delay, () {
    _resizeSettleTimer = null;
    _metricsResizing = false;
    _recomputeDesktopResizingState();
  });
}

/// 主动触发一次窗口缩放直通脉冲（用于最大化/还原/全屏切换与 didChangeMetrics 捕获）
void notifyDesktopResizePulse({
  Duration settleDelay = const Duration(milliseconds: 150),
}) {
  _scheduleResizeSettle(settleDelay);
}

/// 将当前 Flutter 主题底色同步给 Win32 宿主窗口 WM_PAINT 背景笔刷，
/// 消除 144Hz 快速拉伸或瞬间最大化边缘的黑/白闪边。
Future<void> syncDesktopWindowBackgroundColor(Color color) async {
  if (!isWindowsDesktopApp) return;
  final argb = color.toARGB32();
  if (_lastSyncedHostBgArgb == argb) return;
  _lastSyncedHostBgArgb = argb;
  try {
    await _desktopWindowChannel.invokeMethod<bool>(
      'setBackgroundColor',
      {'color': argb},
    );
  } catch (_) {
    // 测试环境或非原生宿主静默忽略
  }
}

/// 全局桌面端 `Ctrl+K` 星穹命令面板唤起回调（由壳层注册，支持任意页面快捷键或顶栏搜索胶囊唤起）
VoidCallback? desktopCommandPaletteTrigger;

bool _windowStateListenerRegistered = false;

/// 初始化桌面端原生窗口状态同步监听器（接收 Win32 推送的最大化/全屏/置顶变更）
Future<void> ensureDesktopWindowBridgeInitialized() async {
  if (!isWindowsDesktopApp) return;
  if (!_windowStateListenerRegistered) {
    _windowStateListenerRegistered = true;
    _desktopWindowChannel.setMethodCallHandler((call) async {
      if (call.method == 'windowStateChanged' && call.arguments is Map) {
        _applyWindowStateMap(call.arguments as Map);
      } else if (call.method == 'windowResizeStateChanged' &&
          call.arguments is Map) {
        final raw = call.arguments as Map;
        if (raw['isResizing'] is bool) {
          _setNativeLiveResizing(raw['isResizing'] as bool);
        }
      } else if (call.method == 'bossKeyToggled' && call.arguments is Map) {
        final hidden = (call.arguments as Map)['hidden'] == true;
        desktopHiddenInTrayNotifier.value = hidden;
        if (hidden) {
          desktopMuteAudioOnBossKey?.call();
        }
      } else if (call.method == 'filesDropped' && call.arguments is Map) {
        final rawPaths = (call.arguments as Map)['paths'];
        if (rawPaths is List) {
          final paths = rawPaths
              .map((e) => e?.toString().trim() ?? '')
              .where((e) => e.isNotEmpty)
              .toList();
          if (paths.isNotEmpty) {
            _desktopDroppedFilesController.add(paths);
          }
        }
      }
      return null;
    });
  }
  await syncDesktopWindowState();
}

void _applyWindowStateMap(Map raw) {
  if (raw['isMaximized'] is bool) {
    desktopMaximizedNotifier.value = raw['isMaximized'] as bool;
  }
  if (raw['isFullscreen'] is bool) {
    desktopFullscreenNotifier.value = raw['isFullscreen'] as bool;
  }
  if (raw['isAlwaysOnTop'] is bool) {
    desktopAlwaysOnTopNotifier.value = raw['isAlwaysOnTop'] as bool;
  }
}

Future<void> syncDesktopWindowState() async {
  if (!isWindowsDesktopApp) return;
  try {
    final res =
        await _desktopWindowChannel.invokeMethod<dynamic>('getWindowState');
    if (res is Map) {
      _applyWindowStateMap(res);
    }
  } catch (_) {
    // 测试环境或非 Windows 宿主静默跳过
  }
}

/// 启动原生无延迟拖拽窗口（支持 Windows 拖顶自动最大化与 Aero Snap 分屏）
Future<bool> startDesktopWindowDragging() async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>('startDragging');
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<void> minimizeDesktopWindow() async {
  if (!isWindowsDesktopApp) return;
  try {
    await _desktopWindowChannel.invokeMethod<bool>('minimize');
  } catch (_) {}
}

Future<bool> toggleDesktopMaximize() async {
  if (!isWindowsDesktopApp) return false;
  // 在原生 ShowWindow(SW_MAXIMIZE/SW_RESTORE) 之前抢先进入轻量直通态，
  // 避免最大化首帧被多层 BackdropFilter 阻塞导致 DWM 放大动画卡顿
  if (!_isInDesktopWindowWidgetTest) {
    notifyDesktopResizePulse(settleDelay: const Duration(milliseconds: 180));
  }
  try {
    final res =
        await _desktopWindowChannel.invokeMethod<bool>('toggleMaximize');
    final next = res == true;
    desktopMaximizedNotifier.value = next;
    return next;
  } on MissingPluginException {
    final next = !desktopMaximizedNotifier.value;
    desktopMaximizedNotifier.value = next;
    return next;
  } catch (_) {
    return desktopMaximizedNotifier.value;
  }
}

Future<void> closeDesktopWindow() async {
  if (!isWindowsDesktopApp) return;
  try {
    await _desktopWindowChannel.invokeMethod<bool>('closeWindow');
  } catch (_) {}
}

Future<bool> setDesktopCloseToTray(bool enabled) async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>(
      'setCloseToTray',
      {'enabled': enabled},
    );
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<bool> hideDesktopWindowToTray() async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>('hideToTray');
    if (res == true) {
      desktopHiddenInTrayNotifier.value = true;
      desktopMuteAudioOnBossKey?.call();
    }
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<bool> restoreDesktopWindowFromTray() async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res =
        await _desktopWindowChannel.invokeMethod<bool>('restoreFromTray');
    if (res == true) {
      desktopHiddenInTrayNotifier.value = false;
    }
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<void> forceQuitDesktopWindow() async {
  if (!isWindowsDesktopApp) return;
  try {
    await _desktopWindowChannel.invokeMethod<bool>('forceQuit');
  } catch (_) {}
}

Future<bool> setDesktopBossKey({
  required bool enabled,
  String combo = 'alt+grave',
}) async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>(
      'setBossKey',
      {'enabled': enabled, 'combo': combo},
    );
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<bool> getDesktopAutoStartEnabled() async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>('getAutoStart');
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<bool> setDesktopAutoStartEnabled(bool enabled) async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>(
      'setAutoStart',
      {'enabled': enabled},
    );
    return res == true;
  } catch (_) {
    return false;
  }
}

Future<bool> setDesktopAlwaysOnTop(bool alwaysOnTop) async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>(
      'setAlwaysOnTop',
      {'alwaysOnTop': alwaysOnTop},
    );
    final next = res == true;
    desktopAlwaysOnTopNotifier.value = next;
    return next;
  } on MissingPluginException {
    desktopAlwaysOnTopNotifier.value = alwaysOnTop;
    return alwaysOnTop;
  } catch (_) {
    return desktopAlwaysOnTopNotifier.value;
  }
}

Future<bool> toggleDesktopAlwaysOnTop() {
  return setDesktopAlwaysOnTop(!desktopAlwaysOnTopNotifier.value);
}

Future<bool> toggleDesktopFullscreen() async {
  if (!isWindowsDesktopApp) return false;
  if (!_isInDesktopWindowWidgetTest) {
    notifyDesktopResizePulse(settleDelay: const Duration(milliseconds: 180));
  }
  try {
    final res =
        await _desktopWindowChannel.invokeMethod<bool>('toggleFullscreen');
    final next = res == true;
    desktopFullscreenNotifier.value = next;
    return next;
  } on MissingPluginException {
    final next = !desktopFullscreenNotifier.value;
    desktopFullscreenNotifier.value = next;
    return next;
  } catch (_) {
    return desktopFullscreenNotifier.value;
  }
}

Future<bool> setDesktopFullscreen(bool fullscreen) async {
  if (!isWindowsDesktopApp) return false;
  if (!_isInDesktopWindowWidgetTest) {
    notifyDesktopResizePulse(settleDelay: const Duration(milliseconds: 180));
  }
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>(
      'setFullscreen',
      {'fullscreen': fullscreen},
    );
    final next = res == true;
    desktopFullscreenNotifier.value = next;
    return next;
  } on MissingPluginException {
    desktopFullscreenNotifier.value = fullscreen;
    return fullscreen;
  } catch (_) {
    return desktopFullscreenNotifier.value;
  }
}

/// 通知 Windows 原生层核验 FlutterView 键盘焦点与 IMM32/TSF 输入法上下文（中文输入法兜底守护）
Future<bool> ensureDesktopImeFocus() async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res =
        await _desktopWindowChannel.invokeMethod<bool>('ensureImeFocus');
    return res == true;
  } catch (_) {
    return false;
  }
}

/// 在 Windows 原生主 UI 线程预补充 COM STA 引用计数，抵消 media_kit 打包的
/// libmpv-2.dll（ao_wasapi::hotplug_uninit）在销毁 Player 时误调用
/// CoUninitialize() 导致主线程 STA 归零、搜狗/微软拼音永久失效的问题。
Future<bool> retainDesktopComSta({int count = 1}) async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>(
      'retainComSta',
      {'count': count.clamp(1, 8)},
    );
    return res == true;
  } catch (_) {
    return false;
  }
}

/// 测试期重置桌面窗口通道状态辅助方法
void debugResetDesktopWindowState() {
  _resizeSettleTimer?.cancel();
  _resizeSettleTimer = null;
  _nativeLiveResizing = false;
  _metricsResizing = false;
  _lastSyncedHostBgArgb = null;
  desktopResizingNotifier.value = false;
  desktopLiveDragResizingNotifier.value = false;
  desktopFullscreenNotifier.value = false;
  desktopMaximizedNotifier.value = false;
  desktopAlwaysOnTopNotifier.value = false;
  desktopCommandPaletteTrigger = null;
}

/// Windows 桌面端全局快捷键监听壳层：
/// - F11：一键切换真无边框全屏剧场模式
/// - Esc：处于全屏且无上层弹窗时退出全屏
/// - Ctrl + K：唤起桌面端全局星穹命令面板（快速搜索角色/世界书/动作）
/// - Ctrl + , ：快捷直达系统与外观设置（非输入态）
/// - Ctrl + M ：快捷直达模型与语音接口中心（非输入态）
class DesktopShortcutScope extends StatefulWidget {
  const DesktopShortcutScope({
    super.key,
    required this.router,
    required this.child,
  });

  final GoRouter router;
  final Widget child;

  @override
  State<DesktopShortcutScope> createState() => _DesktopShortcutScopeState();
}

class _DesktopShortcutScopeState extends State<DesktopShortcutScope>
    with WidgetsBindingObserver {
  bool _registered = false;
  FocusNode? _lastEditableFocusNode;
  Size? _lastLogicalViewSize;

  Size? _currentLogicalViewSize() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return null;
    final view = views.first;
    final dpr = view.devicePixelRatio;
    if (dpr <= 0) return null;
    return Size(view.physicalSize.width / dpr, view.physicalSize.height / dpr);
  }

  @override
  void initState() {
    super.initState();
    if (isWindowsDesktopApp) {
      ensureDesktopWindowBridgeInitialized();
      _lastLogicalViewSize = _currentLogicalViewSize();
      HardwareKeyboard.instance.addHandler(_handleKeyEvent);
      FocusManager.instance.addListener(_handlePrimaryFocusChanged);
      WidgetsBinding.instance.addObserver(this);
      _registered = true;
    }
  }

  @override
  void dispose() {
    if (_registered) {
      HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
      FocusManager.instance.removeListener(_handlePrimaryFocusChanged);
      WidgetsBinding.instance.removeObserver(this);
    }
    _lastEditableFocusNode = null;
    _lastLogicalViewSize = null;
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (!isWindowsDesktopApp || _isInDesktopWindowWidgetTest) return;
    final nextSize = _currentLogicalViewSize();
    if (nextSize == null) return;
    final prev = _lastLogicalViewSize;
    _lastLogicalViewSize = nextSize;
    if (prev != null &&
        ((nextSize.width - prev.width).abs() > 0.5 ||
            (nextSize.height - prev.height).abs() > 0.5)) {
      notifyDesktopResizePulse();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        isWindowsDesktopApp &&
        _isEditableFocused()) {
      ensureDesktopImeFocus();
    }
  }

  void _handlePrimaryFocusChanged() {
    if (!isWindowsDesktopApp) return;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) {
      _lastEditableFocusNode = null;
      return;
    }
    if (_isEditableNode(primary)) {
      if (!identical(primary, _lastEditableFocusNode)) {
        _lastEditableFocusNode = primary;
        ensureDesktopImeFocus();
      }
    } else {
      _lastEditableFocusNode = null;
    }
  }

  bool _isEditableNode(FocusNode? node) {
    final ctx = node?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _isEditableFocused() => _isEditableNode(FocusManager.instance.primaryFocus);

  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.f11) {
      toggleDesktopFullscreen();
      return true;
    }

    if (key == LogicalKeyboardKey.escape) {
      // 命令面板打开时优先由命令面板自行消费 ESC，禁止同时退出全屏
      if (desktopCommandPaletteOpenNotifier.value) {
        return false;
      }
      // 纯享模式等局部上层视图优先消费 ESC
      final interceptor = desktopEscapeInterceptor;
      if (interceptor != null && interceptor()) {
        return true;
      }
      if (desktopFullscreenNotifier.value) {
        setDesktopFullscreen(false);
        return true;
      }
    }

    final ctrl = HardwareKeyboard.instance.isControlPressed;
    if (ctrl && key == LogicalKeyboardKey.keyK) {
      final trigger = desktopCommandPaletteTrigger;
      if (trigger != null) {
        trigger();
        return true;
      }
    }

    if (ctrl && !_isEditableFocused()) {
      if (key == LogicalKeyboardKey.comma) {
        widget.router.push('/settings');
        return true;
      }
      if (key == LogicalKeyboardKey.keyM) {
        widget.router.push('/model-hub');
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
