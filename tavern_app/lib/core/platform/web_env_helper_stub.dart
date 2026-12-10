/// 非 Web 平台与测试环境默认桩实现（支持测试期临时覆写模拟手机微信浏览器）
bool? _debugMobileUserAgentOverride;
bool? _debugConstrainedWebViewOverride;

void debugSetWebEnvOverride({
  bool? mobileUserAgent,
  bool? constrainedInAppWebView,
}) {
  _debugMobileUserAgentOverride = mobileUserAgent;
  _debugConstrainedWebViewOverride = constrainedInAppWebView;
}

bool get isMobileUserAgent => _debugMobileUserAgentOverride ?? false;

bool get isConstrainedInAppWebView => _debugConstrainedWebViewOverride ?? false;

int get webInitialViewportWidth => 0;
