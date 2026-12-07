import 'dart:js_interop';

@JS('window.open')
external JSAny? _windowOpen(JSString url, JSString target);

bool openExternalUrl(String url) {
  final clean = url.trim();
  if (clean.isEmpty) return false;
  try {
    _windowOpen(clean.toJS, '_blank'.toJS);
    return true;
  } catch (_) {
    return false;
  }
}
