import 'app_icon_helper_stub.dart'
    if (dart.library.js_interop) 'app_icon_helper_web.dart' as impl;

/// 跨平台切换 APP 图标：
/// - Android 端通过原生 activity-alias 动态切换手机桌面 Launcher 图标
/// - Web 端实时切换浏览器标签页 favicon 与 apple-touch-icon
Future<void> applyAppIcon(String styleName, String webIconUrl) =>
    impl.applyAppIcon(styleName, webIconUrl);
