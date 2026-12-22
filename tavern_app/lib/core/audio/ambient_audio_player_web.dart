import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

web.HTMLAudioElement? _ambientAudio;
String? _ambientBlobUrl;

void _cleanupWebAmbient() {
  final audio = _ambientAudio;
  _ambientAudio = null;
  if (audio != null) {
    try {
      audio.pause();
      audio.src = '';
      audio.load();
    } catch (_) {}
  }
  final url = _ambientBlobUrl;
  _ambientBlobUrl = null;
  if (url != null) {
    try {
      web.URL.revokeObjectURL(url);
    } catch (_) {}
  }
}

Future<void> playAmbientLoopWav({
  required Uint8List wavBytes,
  required double volume,
}) async {
  _cleanupWebAmbient();
  try {
    final blob = web.Blob(
      <JSAny>[wavBytes.toJS].toJS,
      web.BlobPropertyBag(type: 'audio/wav'),
    );
    final url = web.URL.createObjectURL(blob);
    final audio = web.HTMLAudioElement()
      ..src = url
      ..loop = true
      ..volume = volume.clamp(0.0, 1.0);
    _ambientAudio = audio;
    _ambientBlobUrl = url;
    await audio.play().toDart;
  } catch (_) {
    _cleanupWebAmbient();
  }
}

Future<void> setAmbientLoopVolume(double volume) async {
  try {
    if (_ambientAudio != null) {
      _ambientAudio!.volume = volume.clamp(0.0, 1.0);
    }
  } catch (_) {}
}

Future<void> stopAmbientLoop() async {
  _cleanupWebAmbient();
}
