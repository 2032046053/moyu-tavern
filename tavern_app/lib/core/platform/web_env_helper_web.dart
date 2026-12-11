import 'package:web/web.dart' as web;

bool? _debugMobileUserAgentOverride;
bool? _debugTabletUserAgentOverride;
bool? _debugConstrainedWebViewOverride;

void debugSetWebEnvOverride({
  bool? mobileUserAgent,
  bool? tabletUserAgent,
  bool? constrainedInAppWebView,
}) {
  _debugMobileUserAgentOverride = mobileUserAgent;
  _debugTabletUserAgentOverride = tabletUserAgent;
  _debugConstrainedWebViewOverride = constrainedInAppWebView;
}

String _safeUserAgent() {
  try {
    return web.window.navigator.userAgent;
  } catch (_) {
    return '';
  }
}

int _safeMaxTouchPoints() {
  try {
    return web.window.navigator.maxTouchPoints;
  } catch (_) {
    return 0;
  }
}

/// 纯函数：根据 UA 与触控点数识别 iPad / iPadOS 桌面伪装 / 安卓平板
bool detectTabletUserAgent(String rawUa, {int maxTouchPoints = 0}) {
  final ua = rawUa.toLowerCase();
  if (ua.isEmpty) return false;
  if (ua.contains('ipad') || ua.contains('tablet')) return true;
  if (ua.contains('macintosh') && maxTouchPoints > 1) return true;
  if ((ua.contains('android') || ua.contains('harmonyos')) &&
      !ua.contains('mobile')) {
    return true;
  }
  return false;
}

/// 纯函数：识别小屏手机 UA（排除 iPad 与安卓平板，防止平板被按低内存手机误降画质）
bool detectMobileUserAgent(String rawUa, {int maxTouchPoints = 0}) {
  final ua = rawUa.toLowerCase();
  if (ua.isEmpty) return false;
  if (detectTabletUserAgent(ua, maxTouchPoints: maxTouchPoints)) {
    return false;
  }
  return ua.contains('iphone') ||
      ua.contains('ipod') ||
      ua.contains('mobile') ||
      ua.contains('micromessenger') ||
      ua.contains('android') ||
      ua.contains('harmonyos');
}

/// 判断当前浏览器是否为平板终端（iPad / iPadOS 桌面模式 / 安卓平板）
bool get isTabletUserAgent {
  final override = _debugTabletUserAgentOverride;
  if (override != null) return override;
  return detectTabletUserAgent(
    _safeUserAgent(),
    maxTouchPoints: _safeMaxTouchPoints(),
  );
}

/// 判断当前浏览器是否为小屏手机终端 UA（Android 手机 / iPhone / 移动端浏览器）
bool get isMobileUserAgent {
  final override = _debugMobileUserAgentOverride;
  if (override != null) return override;
  return detectMobileUserAgent(
    _safeUserAgent(),
    maxTouchPoints: _safeMaxTouchPoints(),
  );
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
