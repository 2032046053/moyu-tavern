import 'app_icon_helper_stub.dart'
    if (dart.library.js_interop) 'app_icon_helper_web.dart' as impl;

/// 在 Web 端实时切换浏览器标签页图标与 apple-touch-icon
void applyWebAppIcon(String iconUrl) => impl.applyWebAppIcon(iconUrl);
