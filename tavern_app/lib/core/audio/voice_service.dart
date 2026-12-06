import 'dart:async';
import 'package:flutter/services.dart';

/// 原生安卓麦克风录音与语音回放桥接服务
/// - 在安卓真机上通过 MethodChannel 调用系统 MediaRecorder / MediaPlayer 录制与播放真实 .m4a 语音
/// - 在测试环境或未授权麦克风时平滑回退到计时模拟，确保绝不崩溃
class VoiceService {
  VoiceService._();
  static final VoiceService instance = VoiceService._();

  static const MethodChannel _channel =
      MethodChannel('icu.moyubooks.tavern/voice');

  String? _activePlayingId;
  Timer? _fallbackPlayTimer;

  String? get activePlayingId => _activePlayingId;

  /// 请求权限并启动录音；返回是否成功进入录音状态
  Future<bool> startRecording() async {
    try {
      final ok = await _channel.invokeMethod<bool>('startRecording');
      return ok ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }

  /// 结束录音并返回录制的本地音频文件路径（模拟模式下返回 null）
  Future<String?> stopRecording() async {
    try {
      final path = await _channel.invokeMethod<String>('stopRecording');
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 取消当前录音并清理临时文件
  Future<void> cancelRecording() async {
    try {
      await _channel.invokeMethod<void>('cancelRecording');
    } on MissingPluginException {
      // 模拟环境无需清理
    } on PlatformException {
      // 忽略异常
    }
  }

  /// 播放指定语音消息
  Future<void> playVoice({
    required String messageId,
    required String? filePath,
    required int durationSec,
    required VoidCallback onStateChanged,
  }) async {
    await stopPlaying(onStateChanged: onStateChanged);
    _activePlayingId = messageId;
    onStateChanged();

    var handledNatively = false;
    if (filePath != null && filePath.isNotEmpty) {
      try {
        final started = await _channel.invokeMethod<bool>(
          'playAudio',
          {'path': filePath},
        );
        handledNatively = started ?? false;
      } on MissingPluginException {
        handledNatively = false;
      } on PlatformException {
        handledNatively = false;
      }
    }

    // 无论原生播放还是模拟预览，均按语音时长驱动播放状态自动复位
    final waitSeconds = durationSec.clamp(1, 60);
    _fallbackPlayTimer = Timer(Duration(seconds: waitSeconds), () {
      if (_activePlayingId == messageId) {
        _activePlayingId = null;
        if (handledNatively) {
          _channel.invokeMethod<void>('stopAudio').catchError((_) {});
        }
        onStateChanged();
      }
    });
  }

  Future<void> stopPlaying({VoidCallback? onStateChanged}) async {
    _fallbackPlayTimer?.cancel();
    _fallbackPlayTimer = null;
    final hadActive = _activePlayingId != null;
    _activePlayingId = null;
    try {
      await _channel.invokeMethod<void>('stopAudio');
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
    if (hadActive && onStateChanged != null) {
      onStateChanged();
    }
  }
}
