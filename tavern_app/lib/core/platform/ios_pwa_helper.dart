import 'package:flutter/foundation.dart';
import 'ios_pwa_helper_stub.dart'
    if (dart.library.js_interop) 'ios_pwa_helper_web.dart' as impl;

/// 当前是否运行在 iOS / iPadOS 浏览器（Web 端）
bool get isIosWebBrowser =>
    kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// 当前是否已经通过「添加到主屏幕」以独立全屏 PWA 模式启动
bool get isRunningAsStandalonePwa => kIsWeb && impl.isStandaloneDisplayMode();

/// 是否需要向用户展示「添加到 iPhone 主屏幕」引导横幅
bool get shouldShowIosInstallPrompt =>
    isIosWebBrowser && !isRunningAsStandalonePwa;
