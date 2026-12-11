import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

const MethodChannel _desktopWindowChannel =
    MethodChannel('icu.moyubooks.tavern/desktop_window');

bool get isWindowsDesktopApp =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

final ValueNotifier<bool> desktopFullscreenNotifier = ValueNotifier<bool>(false);

Future<bool> toggleDesktopFullscreen() async {
  if (!isWindowsDesktopApp) return false;
  try {
    final res = await _desktopWindowChannel.invokeMethod<bool>('toggleFullscreen');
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

/// Windows 桌面端全局快捷键监听壳层：
/// - F11：一键切换真无边框全屏剧场模式
/// - Esc：处于全屏且无上层弹窗时退出全屏
/// - Ctrl + , ：快捷直达系统与外观设置
/// - Ctrl + M ：快捷直达模型与语音接口中心（不在输入框打字时触发）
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

class _DesktopShortcutScopeState extends State<DesktopShortcutScope> {
  bool _registered = false;

  @override
  void initState() {
    super.initState();
    if (isWindowsDesktopApp) {
      HardwareKeyboard.instance.addHandler(_handleKeyEvent);
      _registered = true;
    }
  }

  @override
  void dispose() {
    if (_registered) {
      HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    }
    super.dispose();
  }

  bool _isEditableFocused() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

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
