import 'dart:js_interop';

@JS('window.navigator.standalone')
external JSBoolean? get _iosNavigatorStandalone;

@JS('window.matchMedia')
external _MediaQueryList? _matchMedia(JSString query);

extension type _MediaQueryList(JSObject _) implements JSObject {
  external JSBoolean get matches;
}

bool isStandaloneDisplayMode() {
  try {
    if (_iosNavigatorStandalone?.toDart == true) {
      return true;
    }
    final mql = _matchMedia('(display-mode: standalone)'.toJS);
    if (mql != null && mql.matches.toDart) {
      return true;
    }
  } catch (_) {}
  return false;
}
