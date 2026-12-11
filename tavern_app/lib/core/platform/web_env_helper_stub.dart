/// 非 Web 平台与测试环境默认桩实现（支持测试期临时覆写模拟手机/平板/微信浏览器）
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

/// 纯函数：根据 UA 与触控点数识别 iPad / iPadOS 桌面伪装 / 安卓平板
bool detectTabletUserAgent(String rawUa, {int maxTouchPoints = 0}) {
  final ua = rawUa.toLowerCase();
  if (ua.isEmpty) return false;
  if (ua.contains('ipad') || ua.contains('tablet')) return true;
  // iPadOS 13+ Safari 默认桌面模式 UA 为 Macintosh，但支持多点触控
  if (ua.contains('macintosh') && maxTouchPoints > 1) return true;
  // Android 平板标准 UA 含 android 但不含 mobile（兼容 HarmonyOS 平板）
  if ((ua.contains('android') || ua.contains('harmonyos')) &&
      !ua.contains('mobile')) {
    return true;
  }
  return false;
}

/// 纯函数：识别小屏手机 UA（排除 iPad 与安卓平板，防止平板画质被误降）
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

bool get isMobileUserAgent => _debugMobileUserAgentOverride ?? false;

bool get isTabletUserAgent => _debugTabletUserAgentOverride ?? false;

bool get isConstrainedInAppWebView => _debugConstrainedWebViewOverride ?? false;

int get webInitialViewportWidth => 0;
