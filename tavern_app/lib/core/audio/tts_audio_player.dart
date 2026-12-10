import 'package:flutter/foundation.dart';
import 'tts_audio_player_stub.dart'
    if (dart.library.js_interop) 'tts_audio_player_web.dart'
    if (dart.library.io) 'tts_audio_player_io.dart' as impl;

/// 跨平台角色配音音频播放器（Web 原生 HTMLAudioElement / Android 原生 MediaPlayer）
class TtsAudioPlayer {
  TtsAudioPlayer._();
  static final TtsAudioPlayer instance = TtsAudioPlayer._();

  /// 播放后端生成的角色配音 URL（支持 MP3 / WAV 与播放结束通知）
  Future<void> playUrl({
    required String url,
    double speed = 1.0,
    int fallbackDurationSec = 6,
    required VoidCallback onCompleted,
    required ValueChanged<String> onError,
  }) {
    return impl.playTtsAudioUrl(
      url: url,
      speed: speed,
      fallbackDurationSec: fallbackDurationSec,
      onCompleted: onCompleted,
      onError: onError,
    );
  }

  /// 立即停止当前播放中的角色配音
  Future<void> stop() => impl.stopTtsAudio();
}
