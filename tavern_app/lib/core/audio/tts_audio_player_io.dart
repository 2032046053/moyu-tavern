import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform;
import 'package:flutter/foundation.dart' show TargetPlatform, VoidCallback, ValueChanged, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import '../network/tavern_api_client.dart';
import '../platform/desktop_window_helper.dart';

const MethodChannel _ttsChannel = MethodChannel('icu.moyubooks.tavern/tts_audio');
bool _handlerInstalled = false;
VoidCallback? _pendingOnCompleted;
Timer? _fallbackTimer;

bool get _isWindowsRuntime =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.windows &&
    !Platform.environment.containsKey('FLUTTER_TEST');

Player? _winTtsPlayer;
StreamSubscription<bool>? _winCompletedSub;
StreamSubscription<String>? _winErrorSub;
File? _winTempAudioFile;

void _cleanupWinTempFile() {
  final old = _winTempAudioFile;
  _winTempAudioFile = null;
  if (old != null) {
    try {
      if (old.existsSync()) old.deleteSync();
    } catch (_) {}
  }
}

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

Future<void> _playWindowsTts({
  required String url,
  required double speed,
  required VoidCallback onCompleted,
  required ValueChanged<String> onError,
}) async {
  await stopTtsAudio();
  _pendingOnCompleted = onCompleted;

  try {
    final isNewWinPlayer = _winTtsPlayer == null;
    final player = _winTtsPlayer ??= Player();
    if (isNewWinPlayer) {
      unawaited(retainDesktopComSta());
    }
    await _winCompletedSub?.cancel();
    await _winErrorSub?.cancel();

    _winCompletedSub = player.stream.completed.listen((done) {
      if (!done) return;
      _cleanupWinTempFile();
      final cb = _pendingOnCompleted;
      _pendingOnCompleted = null;
      cb?.call();
    });

    _winErrorSub = player.stream.error.listen((msg) {
      if (msg.trim().isEmpty) return;
      _cleanupWinTempFile();
      _pendingOnCompleted = null;
      onError('Windows 音频播放失败：$msg');
    });

    String playableSource = url.trim();
    if (playableSource.startsWith('data:')) {
      final commaIdx = playableSource.indexOf(',');
      if (commaIdx <= 0) {
        _pendingOnCompleted = null;
        onError('无效的音频数据格式');
        return;
      }
      final header = playableSource.substring(0, commaIdx).toLowerCase();
      final ext = header.contains('wav')
          ? 'wav'
          : (header.contains('ogg') ? 'ogg' : 'mp3');
      final bytes = base64Decode(playableSource.substring(commaIdx + 1));
      final tmp = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}moyu_tts_${DateTime.now().microsecondsSinceEpoch}.$ext',
      );
      await tmp.writeAsBytes(bytes, flush: true);
      _winTempAudioFile = tmp;
      playableSource = tmp.path;
    } else if (playableSource.startsWith('/')) {
      playableSource = '${TavernApiClient.instance.baseUrl}$playableSource';
    }

    await player.setRate(speed.clamp(0.75, 1.35));
    await player.setVolume(100);
    await player.open(Media(playableSource), play: true);
  } catch (e) {
    _cleanupWinTempFile();
    _pendingOnCompleted = null;
    onError('无法启动 Windows 音频播放：$e');
  }
}

Future<void> playTtsAudioUrl({
  required String url,
  double speed = 1.0,
  int fallbackDurationSec = 6,
  required VoidCallback onCompleted,
  required ValueChanged<String> onError,
}) async {
  if (_isWindowsRuntime) {
    await _playWindowsTts(
      url: url,
      speed: speed,
      onCompleted: onCompleted,
      onError: onError,
    );
    return;
  }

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
    // 测试环境或非原生环境：用轻量计时器优雅复位，绝不崩溃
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
  if (_isWindowsRuntime) {
    try {
      await _winCompletedSub?.cancel();
      await _winErrorSub?.cancel();
      _winCompletedSub = null;
      _winErrorSub = null;
      await _winTtsPlayer?.stop();
    } catch (_) {}
    _cleanupWinTempFile();
    return;
  }
  try {
    await _ttsChannel.invokeMethod<void>('stop');
  } on MissingPluginException {
    // 忽略
  } on PlatformException {
    // 忽略
  }
}
