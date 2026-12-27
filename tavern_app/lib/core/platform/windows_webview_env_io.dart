import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:webview_windows/webview_windows.dart';

const String kWindowsWebView2Args =
    '--disable-features=msWebOOUI,msEdgeMiniMenu,msPdfOOUI,'
    'CalculateNativeWinOcclusion,AutofillServerCommunication,'
    'msEdgeMouseGestureDefaultEnabled,msEdgeVisualSearch '
    '--disable-background-timer-throttling '
    '--disable-renderer-backgrounding '
    '--autoplay-policy=no-user-gesture-required';

Future<void>? _envInitFuture;
bool _prewarmScheduled = false;

bool _isFlutterTestBinding() {
  try {
    return WidgetsBinding.instance.runtimeType.toString().contains('Test');
  } catch (_) {
    return false;
  }
}

Future<void> ensureWindowsWebView2EnvironmentReady() {
  if (!Platform.isWindows || _isFlutterTestBinding()) {
    return Future<void>.value();
  }
  return _envInitFuture ??= _initEnvironmentOnce();
}

Future<void> _initEnvironmentOnce() async {
  try {
    await WebviewController.initializeEnvironment(
      additionalArguments: kWindowsWebView2Args,
    );
  } catch (_) {
    // 若已由其他组件提前初始化或系统暂未安装 WebView2 Runtime，静默降级交由具体视图报错提示
  }
}

void scheduleWindowsWebView2Prewarm() {
  if (!Platform.isWindows || _prewarmScheduled || _isFlutterTestBinding()) {
    return;
  }
  _prewarmScheduled = true;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    Timer(const Duration(milliseconds: 1200), () {
      unawaited(ensureWindowsWebView2EnvironmentReady());
    });
  });
}
