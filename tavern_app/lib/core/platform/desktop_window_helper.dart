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

  @override
  void initState() {
    super.initState();
    if (isWindowsDesktopApp) {
      ensureDesktopWindowBridgeInitialized();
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
    super.dispose();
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

    if (key == LogicalKeyboardKey.escape && desktopFullscreenNotifier.value) {
      setDesktopFullscreen(false);
      return false;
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
