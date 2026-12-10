import 'package:web/web.dart' as web;

bool? _debugMobileUserAgentOverride;
bool? _debugConstrainedWebViewOverride;

void debugSetWebEnvOverride({
  bool? mobileUserAgent,
  bool? constrainedInAppWebView,
}) {
  _debugMobileUserAgentOverride = mobileUserAgent;
  _debugConstrainedWebViewOverride = constrainedInAppWebView;
}

String _safeUserAgent() {
  try {
    return web.window.navigator.userAgent;
  } catch (_) {
    return '';
  }
}

/// 判断当前浏览器是否为移动终端 UA（Android / iOS / 微信 / QQ / 移动端浏览器）
bool get isMobileUserAgent {
  final override = _debugMobileUserAgentOverride;
  if (override != null) return override;
  final ua = _safeUserAgent().toLowerCase();
  if (ua.isEmpty) return false;
  return ua.contains('android') ||
      ua.contains('iphone') ||
      ua.contains('ipad') ||
      ua.contains('ipod') ||
      ua.contains('mobile') ||
      ua.contains('micromessenger') ||
      ua.contains('harmonyos');
}

/// 判断当前是否为内存与 WebGL 限制严苛的内置 WebView（如微信 XWeb/TBS、QQ 内置浏览器、微博、钉钉等）
/// 这类容器在 CanvasKit WebGL 上叠加 `<video>` HtmlElementView 极易触发原生渲染进程崩溃。
bool get isConstrainedInAppWebView {
  final override = _debugConstrainedWebViewOverride;
  if (override != null) return override;
  final ua = _safeUserAgent().toLowerCase();
  if (ua.isEmpty) return false;
  return ua.contains('micromessenger') ||
      ua.contains('miniprogram') ||
      ua.contains('mqqbrowser') ||
      ua.contains(' qq/') ||
      ua.contains('weibo') ||
      ua.contains('dingtalk') ||
      ua.contains('aliapp') ||
      ua.contains('xweb');
}

/// 获取浏览器当前初始视口宽度，用于在 main() 启动首帧前动态收紧手机端 imageCache 上限
int get webInitialViewportWidth {
  try {
    return web.window.innerWidth;
  } catch (_) {
    return 0;
  }
}
