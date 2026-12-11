export 'external_link_opener_stub.dart'
    if (dart.library.js_interop) 'external_link_opener_web.dart'
    if (dart.library.io) 'external_link_opener_io.dart';
