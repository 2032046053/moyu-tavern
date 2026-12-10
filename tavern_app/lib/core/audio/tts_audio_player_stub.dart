import 'dart:async';
import 'package:flutter/foundation.dart';

Timer? _stubTimer;

Future<void> playTtsAudioUrl({
  required String url,
  double speed = 1.0,
  int fallbackDurationSec = 6,
  required VoidCallback onCompleted,
  required ValueChanged<String> onError,
}) async {
  _stubTimer?.cancel();
  _stubTimer = Timer(Duration(seconds: fallbackDurationSec.clamp(1, 20)), () {
    onCompleted();
  });
}

Future<void> stopTtsAudio() async {
  _stubTimer?.cancel();
  _stubTimer = null;
}
