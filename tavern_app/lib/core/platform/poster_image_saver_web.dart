import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

Future<String?> savePosterPngBytes({
  required Uint8List bytes,
  required String suggestedFileName,
}) async {
  final cleanName = suggestedFileName.endsWith('.png')
      ? suggestedFileName
      : '$suggestedFileName.png';
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'image/png'),
  );
  final url = web.URL.createObjectURL(blob);
  try {
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = cleanName
      ..style.display = 'none';
    web.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
    return cleanName;
  } finally {
    web.URL.revokeObjectURL(url);
  }
}
