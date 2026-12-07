import 'external_link_helper_stub.dart'
    if (dart.library.js_interop) 'external_link_helper_web.dart' as impl;

/// 尝试在浏览器/外部打开指定链接；若当前平台不支持直接跳转则返回 false（由调用方回退到剪贴板提示）
bool tryOpenExternalUrl(String url) => impl.openExternalUrl(url);
