import 'dart:async';
import 'package:flutter/services.dart';

const MethodChannel _ttsChannel = MethodChannel('icu.moyubooks.tavern/tts_audio');
bool _handlerInstalled = false;
VoidCallback? _pendingOnCompleted;
Timer? _fallbackTimer;

void _ensureHandler() {
  if (_handlerInstalled) return;
  _handlerInstalled = true;
  _ttsChannel.setMethodCallHandler((call) async {
    if (call.method == 'onCompleted') {
      _fallbackTimer?.cancel();
      _fallbackTimer = null;
      final cb = _pendingOnCompleted;
      _pendingOnCompleted = null;
      cb?.call();
    }
  });
}

Future<void> playTtsAudioUrl({
  required String url,
  double speed = 1.0,
  int fallbackDurationSec = 6,
  required VoidCallback onCompleted,
  required ValueChanged<String> onError,
}) async {
  _ensureHandler();
  await stopTtsAudio();
  _pendingOnCompleted = onCompleted;

  try {
    final started = await _ttsChannel.invokeMethod<bool>(
      'playUrl',
      {'url': url, 'speed': speed.clamp(0.75, 1.35)},
    );
    if (started == true) {
      return;
    }
    _pendingOnCompleted = null;
    onError('无法启动手机音频播放，请重试');
  } on MissingPluginException {
    // 测试环境或桌面非 Web 调试环境：用轻量计时器优雅复位，绝不崩溃
    _fallbackTimer = Timer(
      Duration(seconds: fallbackDurationSec.clamp(1, 12)),
      () {
        final cb = _pendingOnCompleted;
        _pendingOnCompleted = null;
        cb?.call();
      },
    );
  } on PlatformException catch (e) {
    _pendingOnCompleted = null;
    onError(e.message ?? '音频播放失败');
  }
}

Future<void> stopTtsAudio() async {
  _fallbackTimer?.cancel();
  _fallbackTimer = null;
  _pendingOnCompleted = null;
  try {
    await _ttsChannel.invokeMethod<void>('stop');
  } on MissingPluginException {
    // 忽略
  } on PlatformException {
    // 忽略
  }
}
