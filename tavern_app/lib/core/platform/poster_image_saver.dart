import 'dart:typed_data';
import 'poster_image_saver_stub.dart'
    if (dart.library.io) 'poster_image_saver_io.dart'
    if (dart.library.js_interop) 'poster_image_saver_web.dart' as impl;

Future<String?> savePosterPngBytes({
  required Uint8List bytes,
  required String suggestedFileName,
}) =>
    impl.savePosterPngBytes(
      bytes: bytes,
      suggestedFileName: suggestedFileName,
    );
