import 'dart:async';
import 'dart:js_interop';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

web.HTMLAudioElement? _activeAudio;
String? _activeBlobUrl;
int _playToken = 0;

void _cleanupActiveAudio() {
  final audio = _activeAudio;
  _activeAudio = null;
  if (audio != null) {
    try {
      audio.pause();
      audio.src = '';
      audio.load();
    } catch (_) {}
  }
  final blobUrl = _activeBlobUrl;
  _activeBlobUrl = null;
  if (blobUrl != null) {
    try {
      web.URL.revokeObjectURL(blobUrl);
    } catch (_) {}
  }
}

Future<void> playTtsAudioUrl({
  required String url,
  double speed = 1.0,
  int fallbackDurationSec = 6,
  required VoidCallback onCompleted,
  required ValueChanged<String> onError,
}) async {
  _playToken += 1;
  final myToken = _playToken;
  _cleanupActiveAudio();

  try {
    final resp = await http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 25));
    if (myToken != _playToken) return;
    if (resp.statusCode < 200 || resp.statusCode >= 300 || resp.bodyBytes.isEmpty) {
      onError('语音音频加载失败（HTTP ${resp.statusCode}）');
      return;
    }

    final contentType =
        (resp.headers['content-type'] ?? 'audio/mpeg').split(';').first.trim();
    final blob = web.Blob(
      <JSAny>[resp.bodyBytes.toJS].toJS,
      web.BlobPropertyBag(type: contentType.isEmpty ? 'audio/mpeg' : contentType),
    );
    final blobUrl = web.URL.createObjectURL(blob);
    if (myToken != _playToken) {
      web.URL.revokeObjectURL(blobUrl);
      return;
    }

    final audio = web.HTMLAudioElement()
      ..src = blobUrl
      ..preload = 'auto'
      ..playbackRate = speed.clamp(0.75, 1.35);
    _activeAudio = audio;
    _activeBlobUrl = blobUrl;

    audio.addEventListener(
      'ended',
      ((web.Event _) {
        if (myToken != _playToken) return;
        _cleanupActiveAudio();
        onCompleted();
      }).toJS,
    );
    audio.addEventListener(
      'error',
      ((web.Event _) {
        if (myToken != _playToken) return;
        _cleanupActiveAudio();
        onError('浏览器无法解码此语音格式，请重试');
      }).toJS,
    );

    await audio.play().toDart;
  } catch (e) {
    if (myToken != _playToken) return;
    _cleanupActiveAudio();
    final msg = e.toString();
    if (msg.contains('NotAllowedError') || msg.contains('user didn\'t interact')) {
      onError('浏览器拦截了自动发声，请点击消息旁的播放键即可聆听');
    } else {
      onError('播放角色语音失败：$msg');
    }
  }
}

Future<void> stopTtsAudio() async {
  _playToken += 1;
  _cleanupActiveAudio();
}
