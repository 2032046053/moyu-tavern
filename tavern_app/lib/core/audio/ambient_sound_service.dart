import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import '../../features/chat/domain/chat_message.dart';
import '../../shared/widgets/theme_ambient_effects.dart';
import 'ambient_audio_player_stub.dart'
    if (dart.library.io) 'ambient_audio_player_io.dart'
    if (dart.library.js_interop) 'ambient_audio_player_web.dart' as backend;

/// 墨屿酒馆 · 氛围白噪音音轨枚举（纯算法离线合成 WAV，零外部素材体积）
enum AmbientSoundTrack {
  off,
  rain,
  fireplace,
  ocean,
  nightBreeze,
}

extension AmbientSoundTrackMeta on AmbientSoundTrack {
  String get id => name;

  String get emoji => switch (this) {
        AmbientSoundTrack.off => '🔇',
        AmbientSoundTrack.rain => '🌧️',
        AmbientSoundTrack.fireplace => '🔥',
        AmbientSoundTrack.ocean => '🌊',
        AmbientSoundTrack.nightBreeze => '🌙',
      };

  String get label => switch (this) {
        AmbientSoundTrack.off => '静音',
        AmbientSoundTrack.rain => '细雨滴答',
        AmbientSoundTrack.fireplace => '壁炉暖火',
        AmbientSoundTrack.ocean => '深夜海浪',
        AmbientSoundTrack.nightBreeze => '晚风轻拂',
      };

  String get subtitle => switch (this) {
        AmbientSoundTrack.off => '关闭环境声',
        AmbientSoundTrack.rain => '微凉细雨敲打酒馆窗棂',
        AmbientSoundTrack.fireplace => '温暖木柴轻响与低频火光',
        AmbientSoundTrack.ocean => '舒缓海浪潮汐轻拍海岸',
        AmbientSoundTrack.nightBreeze => '夜风拂过檐角与静谧微鸣',
      };
}

/// 场景氛围自动识别结果（纯本地零 Token 规则匹配）
@immutable
class DetectedSceneAmbient {
  const DetectedSceneAmbient({
    required this.effectType,
    required this.label,
    required this.emoji,
    required this.recommendedTrack,
  });

  final ThemeAmbientEffectType effectType;
  final String label;
  final String emoji;
  final AmbientSoundTrack recommendedTrack;
}

/// 根据最新剧情正文 + 状态栏（时间/地点/心境）自动识别场景天气粒子与氛围声
class SceneAmbientDetector {
  static DetectedSceneAmbient? detect({
    String latestText = '',
    CharacterStatusData? status,
  }) {
    final buf = StringBuffer()
      ..write(status?.timeText ?? '')
      ..write(' ')
      ..write(status?.location ?? '')
      ..write(' ')
      ..write(status?.mood ?? '')
      ..write(' ');
    final clipped = latestText.length > 420
        ? latestText.substring(latestText.length - 420)
        : latestText;
    buf.write(clipped);
    final text = buf.toString().toLowerCase();
    if (text.trim().isEmpty) return null;

    bool hasAny(List<String> keys) => keys.any(text.contains);

    if (hasAny(const ['雨', '暴雨', '雷雨', '雨夜', '细雨', '雨滴', '打伞', '淋湿'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.nightRain,
        label: '雨夜微岚',
        emoji: '🌧️',
        recommendedTrack: AmbientSoundTrack.rain,
      );
    }
    if (hasAny(const ['雪', '大雪', '飘雪', '霜', '冰晶', '寒冬', '冬夜'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.snowfall,
        label: '冰晶雪境',
        emoji: '❄️',
        recommendedTrack: AmbientSoundTrack.nightBreeze,
      );
    }
    if (hasAny(const ['樱花', '樱瓣', '落樱', '花瓣', '桃林', '花雨'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.petals,
        label: '樱吹花雨',
        emoji: '🌸',
        recommendedTrack: AmbientSoundTrack.nightBreeze,
      );
    }
    if (hasAny(const ['玫瑰', '红酒', '晚宴', '舞会', '烛光', '绯红'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.crimsonPetals,
        label: '绯夜玫瑰',
        emoji: '🌹',
        recommendedTrack: AmbientSoundTrack.fireplace,
      );
    }
    if (hasAny(const ['萤火', '黄昏', '夕阳', '暮色', '壁炉', '火炉', '营火', '暖炉', '日落'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.sunsetFireflies,
        label: '暮色流萤',
        emoji: '✨',
        recommendedTrack: AmbientSoundTrack.fireplace,
      );
    }
    if (hasAny(const ['霓虹', '赛博', '电玩', '酒吧', '夜店', 'livehouse', '舞台', '霓虹灯'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.cyberGlow,
        label: '霓虹电光',
        emoji: '⚡',
        recommendedTrack: AmbientSoundTrack.rain,
      );
    }
    if (hasAny(const ['圣光', '教堂', '神社', '祈祷', '羽翼', '天使', '晨光'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.sacredFeathers,
        label: '光羽圣辉',
        emoji: '🕊️',
        recommendedTrack: AmbientSoundTrack.nightBreeze,
      );
    }
    if (hasAny(const ['海边', '海浪', '沙滩', '海岸', '码头', '海风'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.stardust,
        label: '星海潮汐',
        emoji: '🌊',
        recommendedTrack: AmbientSoundTrack.ocean,
      );
    }
    if (hasAny(const ['星空', '银河', '星辰', '月光', '满月', '天台', '深夜'])) {
      return const DetectedSceneAmbient(
        effectType: ThemeAmbientEffectType.stardust,
        label: '星轨夜空',
        emoji: '🌌',
        recommendedTrack: AmbientSoundTrack.nightBreeze,
      );
    }
    return null;
  }
}

@immutable
class AmbientSoundState {
  const AmbientSoundState({
    this.track = AmbientSoundTrack.off,
    this.volume = 0.35,
    this.autoSceneWeather = true,
  });

  final AmbientSoundTrack track;
  final double volume;
  final bool autoSceneWeather;

  bool get isPlaying => track != AmbientSoundTrack.off;

  AmbientSoundState copyWith({
    AmbientSoundTrack? track,
    double? volume,
    bool? autoSceneWeather,
  }) {
    return AmbientSoundState(
      track: track ?? this.track,
      volume: volume ?? this.volume,
      autoSceneWeather: autoSceneWeather ?? this.autoSceneWeather,
    );
  }
}

/// 全局共享氛围白噪音与场景天气联动控制器（聊天剧场 & 番茄专注自习室共用）
class AmbientSoundController extends ValueNotifier<AmbientSoundState> {
  AmbientSoundController._() : super(const AmbientSoundState());

  static final AmbientSoundController instance = AmbientSoundController._();

  final Map<AmbientSoundTrack, Uint8List> _wavCache =
      <AmbientSoundTrack, Uint8List>{};

  Future<void> selectTrack(AmbientSoundTrack track) async {
    if (track == AmbientSoundTrack.off) {
      await stop();
      return;
    }
    value = value.copyWith(track: track);
    final wav = _wavCache.putIfAbsent(track, () => synthesizeAmbientWav(track));
    await backend.playAmbientLoopWav(wavBytes: wav, volume: value.volume);
  }

  Future<void> toggleTrack(AmbientSoundTrack track) async {
    if (value.track == track) {
      await stop();
    } else {
      await selectTrack(track);
    }
  }

  Future<void> setVolume(double vol) async {
    final clamped = vol.clamp(0.05, 1.0);
    value = value.copyWith(volume: clamped);
    if (value.isPlaying) {
      await backend.setAmbientLoopVolume(clamped);
    }
  }

  void setAutoSceneWeather(bool enabled) {
    value = value.copyWith(autoSceneWeather: enabled);
  }

  Future<void> stop() async {
    value = value.copyWith(track: AmbientSoundTrack.off);
    await backend.stopAmbientLoop();
  }

  /// 纯算法合成 2.4 秒无缝淡入淡出循环 16-bit PCM WAV（16kHz 单声道，约 76KB）
  @visibleForTesting
  static Uint8List synthesizeAmbientWav(AmbientSoundTrack track) {
    const sampleRate = 16000;
    const durationMs = 2400;
    final sampleCount = (sampleRate * durationMs) ~/ 1000;
    final samples = Float64List(sampleCount);
    final rng = math.Random(track.index * 9973 + 42);

    double b0 = 0, b1 = 0, b2 = 0, lastOut = 0;
    for (var i = 0; i < sampleCount; i++) {
      final white = rng.nextDouble() * 2.0 - 1.0;
      final t = i / sampleRate;
      double val = 0.0;

      switch (track) {
        case AmbientSoundTrack.rain:
          // 柔和粉噪细雨 + 偶发轻雨滴点缀
          b0 = 0.997 * b0 + white * 0.029;
          b1 = 0.985 * b1 + white * 0.032;
          b2 = 0.950 * b2 + white * 0.048;
          final drop = rng.nextDouble() > 0.9985 ? white * 0.35 : 0.0;
          val = (b0 + b1 + b2 + white * 0.045) * 1.6 + drop;
          break;
        case AmbientSoundTrack.fireplace:
          // 低沉褐噪炉火 + 温暖木柴轻爆裂声
          lastOut = (lastOut + 0.025 * white) / 1.025;
          final flicker = 0.72 + 0.28 * math.sin(2 * math.pi * 0.85 * t);
          final crackle = rng.nextDouble() > 0.9991 ? white * 0.52 : 0.0;
          val = lastOut * 3.1 * flicker + crackle;
          break;
        case AmbientSoundTrack.ocean:
          // 慢速潮汐呼吸波浪包络 + 舒缓沙沙浪花
          lastOut = (lastOut + 0.032 * white) / 1.032;
          final swell = 0.42 + 0.58 * (0.5 - 0.5 * math.cos(2 * math.pi * t / 2.4));
          val = (lastOut * 2.4 + white * 0.04) * swell;
          break;
        case AmbientSoundTrack.nightBreeze:
          // 柔和晚风带通 + 极轻夜蝉泛音
          b0 = 0.994 * b0 + white * 0.022;
          final gust = 0.65 + 0.35 * math.sin(2 * math.pi * t / 2.4);
          final shimmer = 0.015 *
              math.sin(2 * math.pi * 420 * t) *
              (0.5 + 0.5 * math.sin(2 * math.pi * 3.0 * t));
          val = b0 * 2.2 * gust + shimmer;
          break;
        case AmbientSoundTrack.off:
          val = 0.0;
          break;
      }
      samples[i] = val.clamp(-0.92, 0.92);
    }

    // 首尾 80ms 线性交叉淡化，确保无缝循环无咔哒声
    const fadeSamples = 1280;
    for (var i = 0; i < fadeSamples; i++) {
      final w = i / fadeSamples;
      final tailIdx = sampleCount - fadeSamples + i;
      final mixed = samples[i] * w + samples[tailIdx] * (1.0 - w);
      samples[i] = mixed;
      samples[tailIdx] = mixed;
    }

    final dataSize = sampleCount * 2;
    final byteData = ByteData(44 + dataSize);
    void writeAscii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        byteData.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    byteData.setUint32(4, 36 + dataSize, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    byteData.setUint32(16, 16, Endian.little); // PCM header size
    byteData.setUint16(20, 1, Endian.little); // PCM format
    byteData.setUint16(22, 1, Endian.little); // Mono
    byteData.setUint32(24, sampleRate, Endian.little);
    byteData.setUint32(28, sampleRate * 2, Endian.little); // Byte rate
    byteData.setUint16(32, 2, Endian.little); // Block align
    byteData.setUint16(34, 16, Endian.little); // Bits per sample
    writeAscii(36, 'data');
    byteData.setUint32(40, dataSize, Endian.little);

    for (var i = 0; i < sampleCount; i++) {
      final pcm = (samples[i] * 32767.0).round().clamp(-32768, 32767);
      byteData.setInt16(44 + i * 2, pcm, Endian.little);
    }
    return byteData.buffer.asUint8List();
  }
}
