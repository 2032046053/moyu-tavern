import 'windows_webview_env_stub.dart'
    if (dart.library.io) 'windows_webview_env_io.dart' as impl;

/// 确保 Windows Edge WebView2 共享运行环境已完成一次性预热与低干扰启动参数配置：
/// - 关闭 Edge MiniMenu / Web OOUI 等会在点击/选字时弹出原生系统浮窗的特性；
/// - 关闭 CalculateNativeWinOcclusion 与后台定时器节流，确保离屏合成与保活沙盒零卡顿秒开；
/// - 幂等去重，Live2D 与第三方插件沙盒共享同一环境实例，绝不重复初始化。
Future<void> ensureWindowsWebView2EnvironmentReady() =>
    impl.ensureWindowsWebView2EnvironmentReady();

/// 在桌面端应用首帧渲染完毕后的空闲期提前预热 Edge WebView2 进程，
/// 消除首次点击插件时的 1~2 秒冷启动等待。
void scheduleWindowsWebView2Prewarm() => impl.scheduleWindowsWebView2Prewarm();
