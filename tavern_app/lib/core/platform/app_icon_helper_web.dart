import 'dart:js_interop';

@JS('document.querySelectorAll')
external _NodeList _querySelectorAll(JSString selector);

extension type _NodeList(JSObject _) implements JSObject {
  external int get length;
  external _LinkEl? item(int index);
}

extension type _LinkEl(JSObject _) implements JSObject {
  external set href(JSString value);
}

Future<void> applyAppIcon(String styleName, String webIconUrl) async {
  final clean = webIconUrl.trim();
  if (clean.isEmpty) return;
  try {
    final sep = clean.contains('?') ? '&' : '?';
    final bustUrl = '$clean${sep}t=${DateTime.now().millisecondsSinceEpoch}';
    final nodes = _querySelectorAll("link[rel*='icon']".toJS);
    for (var i = 0; i < nodes.length; i++) {
      final el = nodes.item(i);
      if (el != null) {
        el.href = bustUrl.toJS;
      }
    }
  } catch (_) {}
}
