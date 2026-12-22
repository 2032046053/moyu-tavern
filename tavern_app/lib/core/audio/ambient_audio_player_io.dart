import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import '../platform/desktop_window_helper.dart';

bool get _isWindowsRuntime =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.windows &&
    !Platform.environment.containsKey('FLUTTER_TEST');

Player? _ambientPlayer;
File? _ambientTempFile;

void _cleanupAmbientTempFile() {
  final old = _ambientTempFile;
  _ambientTempFile = null;
  if (old != null) {
    try {
      if (old.existsSync()) old.deleteSync();
    } catch (_) {}
  }
}

Future<void> playAmbientLoopWav({
  required Uint8List wavBytes,
  required double volume,
}) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  if (!_isWindowsRuntime) return;
  try {
    final isNew = _ambientPlayer == null;
    final player = _ambientPlayer ??= Player();
    if (isNew) {
      unawaited(retainDesktopComSta());
    }
    await player.stop();
    _cleanupAmbientTempFile();
    final tmp = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}moyu_ambient_${DateTime.now().microsecondsSinceEpoch}.wav',
    );
    await tmp.writeAsBytes(wavBytes, flush: true);
    _ambientTempFile = tmp;
    await player.setPlaylistMode(PlaylistMode.single);
    await player.setVolume((volume.clamp(0.0, 1.0) * 100).clamp(0.0, 100.0));
    await player.open(Media(tmp.path), play: true);
  } catch (_) {}
}

Future<void> setAmbientLoopVolume(double volume) async {
  if (!_isWindowsRuntime) return;
  try {
    await _ambientPlayer?.setVolume(
      (volume.clamp(0.0, 1.0) * 100).clamp(0.0, 100.0),
    );
  } catch (_) {}
}

Future<void> stopAmbientLoop() async {
  if (!_isWindowsRuntime) return;
  try {
    await _ambientPlayer?.stop();
  } catch (_) {}
  _cleanupAmbientTempFile();
}
