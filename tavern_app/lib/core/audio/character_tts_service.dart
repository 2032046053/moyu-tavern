import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../network/tavern_api_client.dart';
import '../../features/characters/domain/character.dart';
import 'tts_audio_player.dart';

/// 朗读模式：仅演角色台词（Galgame 模式）或旁白 + 台词完整有声剧模式
enum VoiceReadMode {
  dialogueOnly,
  fullStory,
}

extension VoiceReadModeExt on VoiceReadMode {
  String get apiValue =>
      this == VoiceReadMode.fullStory ? 'full_story' : 'dialogue_only';

  String get label =>
      this == VoiceReadMode.fullStory ? '旁白 + 台词完整演绎' : '仅演绎角色台词（Galgame）';

  String get shortLabel =>
      this == VoiceReadMode.fullStory ? '全文演播' : '仅念台词';

  static VoiceReadMode fromApi(String? raw) {
    return raw == 'full_story'
        ? VoiceReadMode.fullStory
        : VoiceReadMode.dialogueOnly;
  }
}

/// 单个角色的专属声线与演戏表演配置
@immutable
class CharacterVoiceConfig {
  const CharacterVoiceConfig({
    this.voicePresetId = '',
    this.customVoiceId = '',
    this.actingStyle = '',
    this.readMode = VoiceReadMode.dialogueOnly,
    this.speed = 1.0,
  });

  static const CharacterVoiceConfig empty = CharacterVoiceConfig();

  final String voicePresetId;
  final String customVoiceId;
  final String actingStyle;
  final VoiceReadMode readMode;
  final double speed;

  bool get isCustomized =>
      voicePresetId.trim().isNotEmpty ||
      customVoiceId.trim().isNotEmpty ||
      actingStyle.trim().isNotEmpty ||
      speed != 1.0 ||
      readMode != VoiceReadMode.dialogueOnly;

  factory CharacterVoiceConfig.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return CharacterVoiceConfig.empty;
    final rawSpeed = (json['speed'] as num?)?.toDouble() ?? 1.0;
    return CharacterVoiceConfig(
      voicePresetId: (json['voicePresetId'] ?? '').toString().trim(),
      customVoiceId: (json['customVoiceId'] ?? '').toString().trim(),
      actingStyle: (json['actingStyle'] ?? '').toString().trim(),
      readMode: VoiceReadModeExt.fromApi(json['readMode']?.toString()),
      speed: rawSpeed.clamp(0.75, 1.35),
    );
  }

  Map<String, dynamic> toJson() => {
        'voicePresetId': voicePresetId,
        'customVoiceId': customVoiceId,
        'actingStyle': actingStyle,
        'readMode': readMode.apiValue,
        'speed': double.parse(speed.clamp(0.75, 1.35).toStringAsFixed(2)),
      };

  CharacterVoiceConfig copyWith({
    String? voicePresetId,
    String? customVoiceId,
    String? actingStyle,
    VoiceReadMode? readMode,
    double? speed,
  }) {
    return CharacterVoiceConfig(
      voicePresetId: voicePresetId ?? this.voicePresetId,
      customVoiceId: customVoiceId ?? this.customVoiceId,
      actingStyle: actingStyle ?? this.actingStyle,
      readMode: readMode ?? this.readMode,
      speed: (speed ?? this.speed).clamp(0.75, 1.35),
    );
  }
}

/// 二次元角色声线原型元数据（与后端 10 套官方原型 1:1 同步）
@immutable
class VoicePresetOption {
  const VoicePresetOption({
    required this.id,
    required this.label,
    required this.gender,
    required this.badge,
    required this.description,
    required this.sampleLine,
  });

  final String id;
  final String label;
  final String gender; // 'female' | 'male'
  final String badge;
  final String description;
  final String sampleLine;

  factory VoicePresetOption.fromJson(Map<String, dynamic> j) {
    return VoicePresetOption(
      id: (j['id'] ?? 'sakura_genki').toString(),
      label: (j['label'] ?? '元气樱音少女').toString(),
      gender: (j['gender'] ?? 'female').toString(),
      badge: (j['badge'] ?? '甜美').toString(),
      description: (j['description'] ?? '').toString(),
      sampleLine: (j['sampleLine'] ?? '').toString(),
    );
  }

  static const List<VoicePresetOption> defaults = [
    VoicePresetOption(
      id: 'sakura_genki',
      label: '元气樱音少女',
      gender: 'female',
      badge: '甜美活泼',
      description: '清甜明亮的少女声线，带着笑意与元气尾音',
      sampleLine: '「喂，今晚的位置我可一直帮你留着呢，快坐下来听我说说今天的新发现吧！」',
    ),
    VoicePresetOption(
      id: 'velvet_queen',
      label: '魅惑御姐女王',
      gender: 'female',
      badge: '慵懒撩人',
      description: '丝绒般优雅低缓的御姐声线，吐字从容带笑',
      sampleLine: '「给你一个机会，今晚……你是想带走这颗宝石，还是带走我呢？」',
    ),
    VoicePresetOption(
      id: 'sweet_tsundere',
      label: '反差傲娇学妹',
      gender: 'female',
      badge: '娇嗔反差',
      description: '清脆灵动又容易害羞结巴的少女声线，嘴硬心软',
      sampleLine: '「哼、才不是专门在天台等你呢！只是刚好顺路……你别笑啊！」',
    ),
    VoicePresetOption(
      id: 'cool_ice_maiden',
      label: '清冷白月光',
      gender: 'female',
      badge: '冷艳优雅',
      description: '清冽克制的高冷女声，偶尔流露温柔格外动人',
      sampleLine: '「夜深了，披上这件斗篷。我只说一遍，别冻着自己。」',
    ),
    VoicePresetOption(
      id: 'gentle_healer',
      label: '温柔治愈大姐姐',
      gender: 'female',
      badge: '柔声安抚',
      description: '如深夜暖茶般绵软亲切，极富陪伴与安抚感',
      sampleLine: '「今天一定很累了吧？没关系的，在这里可以慢慢歇一会儿。」',
    ),
    VoicePresetOption(
      id: 'mysterious_whisper',
      label: '幽夜耳语魔女',
      gender: 'female',
      badge: '气声神秘',
      description: '轻柔带气声、充满秘境幻想与微病娇张力',
      sampleLine: '「命运的丝线已经把你带到我身边了……这次，可不许偷偷逃走哦。」',
    ),
    VoicePresetOption(
      id: 'ancient_noble_male',
      label: '清润古风公子',
      gender: 'male',
      badge: '温雅病弱',
      description: '温润如玉、略带书卷气与清雅美感的青年男声',
      sampleLine: '「秋雨微凉，你既踏入这王府小轩，便陪我下完这局残棋再走吧。」',
    ),
    VoicePresetOption(
      id: 'deep_duke_male',
      label: '低沉禁欲公爵',
      gender: 'male',
      badge: '磁性低音',
      description: '低沉醇厚、自带贵族压迫与护短宠溺感',
      sampleLine: '「不必向任何人低头。在我的领地里，你只需站在我身后。」',
    ),
    VoicePresetOption(
      id: 'sunny_boy_male',
      label: '阳光清爽少年',
      gender: 'male',
      badge: '少年澄澈',
      description: '干净爽朗、笑声明快的青年少年声线',
      sampleLine: '「等你好久啦！走吧，趁着晚霞还没散，我们去海边走走！」',
    ),
    VoicePresetOption(
      id: 'playful_rogue_male',
      label: '腹黑戏谑公子',
      gender: 'male',
      badge: '慵懒毒舌',
      description: '漫不经心又带着危险笑意的青年男声',
      sampleLine: '「哟，这就想认输了？真正的赌局……现在才刚刚开始呢。」',
    ),
  ];

  static VoicePresetOption byId(String id) {
    for (final p in defaults) {
      if (p.id == id) return p;
    }
    return defaults.first;
  }

  /// 根据角色名片信息本地快速推断默认贴脸声线（与后端规则一致）
  static String inferPresetId({
    String name = '',
    String title = '',
    List<String> tags = const [],
    String persona = '',
  }) {
    final blob = '$name $title ${tags.join(' ')} $persona'.toLowerCase();
    if (blob.contains('世子') ||
        blob.contains('公子') ||
        blob.contains('裴玄衣') ||
        blob.contains('古风')) {
      if (blob.contains('女') || blob.contains('公主') || blob.contains('她')) {
        return 'cool_ice_maiden';
      }
      return 'ancient_noble_male';
    }
    if (blob.contains('公爵') ||
        blob.contains('执事') ||
        blob.contains('少将') ||
        blob.contains('骑士') ||
        blob.contains('男神')) {
      return 'deep_duke_male';
    }
    if (blob.contains('王子') || blob.contains('学长') || blob.contains('少年')) {
      return 'sunny_boy_male';
    }
    if ((blob.contains('赌徒') || blob.contains('腹黑') || blob.contains('毒舌')) &&
        !blob.contains('女王') &&
        !blob.contains('少女')) {
      return 'playful_rogue_male';
    }
    if (blob.contains('怪盗') ||
        blob.contains('女王') ||
        blob.contains('卡蜜拉') ||
        blob.contains('夜魅') ||
        blob.contains('御姐') ||
        blob.contains('老板娘')) {
      return 'velvet_queen';
    }
    if (blob.contains('傲娇') ||
        blob.contains('反差') ||
        blob.contains('同桌') ||
        blob.contains('陆星辞') ||
        blob.contains('学妹')) {
      return 'sweet_tsundere';
    }
    if (blob.contains('魔女') ||
        blob.contains('占卜') ||
        blob.contains('克苏鲁') ||
        blob.contains('维多利亚') ||
        blob.contains('占星')) {
      return 'mysterious_whisper';
    }
    if (blob.contains('清冷') || blob.contains('冷艳') || blob.contains('白月光')) {
      return 'cool_ice_maiden';
    }
    if (blob.contains('治愈') || blob.contains('温柔') || blob.contains('茶馆')) {
      return 'gentle_healer';
    }
    return 'sakura_genki';
  }
}

/// 玩家个人私有 TTS 渠道配置概要（已脱敏）
@immutable
class UserTtsConfigSummary {
  const UserTtsConfigSummary({
    this.enabled = false,
    this.provider = 'edge',
    this.baseUrl = '',
    this.model = '',
    this.defaultVoice = '',
    this.fallbackToEdge = true,
    this.hasApiKey = false,
    this.apiKeyMasked = '',
  });

  final bool enabled;
  final String provider;
  final String baseUrl;
  final String model;
  final String defaultVoice;
  final bool fallbackToEdge;
  final bool hasApiKey;
  final String apiKeyMasked;

  factory UserTtsConfigSummary.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const UserTtsConfigSummary();
    return UserTtsConfigSummary(
      enabled: j['enabled'] == true,
      provider: (j['provider'] ?? 'edge').toString(),
      baseUrl: (j['baseUrl'] ?? '').toString(),
      model: (j['model'] ?? '').toString(),
      defaultVoice: (j['defaultVoice'] ?? '').toString(),
      fallbackToEdge: j['fallbackToEdge'] != false,
      hasApiKey: j['hasApiKey'] == true,
      apiKeyMasked: (j['apiKeyMasked'] ?? '').toString(),
    );
  }
}

/// 全局角色有声演绎播放与配置状态
@immutable
class CharacterVoicePlaybackState {
  const CharacterVoicePlaybackState({
    this.activeMessageId,
    this.activeCharacterId,
    this.isSynthesizing = false,
    this.isPlaying = false,
    this.emotionLabel = '',
    this.voiceLabel = '',
    this.provider = 'edge',
    this.spokenPreview = '',
    this.lastError = '',
    this.lastNotice = '',
    this.autoSpeakReplies = false,
    this.preferredReadMode = VoiceReadMode.dialogueOnly,
    this.presets = VoicePresetOption.defaults,
    this.activeEngineProvider = 'edge',
    this.officialEngineProvider = 'edge',
    this.userTtsConfig = const UserTtsConfigSummary(),
  });

  final String? activeMessageId;
  final String? activeCharacterId;
  final bool isSynthesizing;
  final bool isPlaying;
  final String emotionLabel;
  final String voiceLabel;
  final String provider;
  final String spokenPreview;
  final String lastError;
  final String lastNotice;
  final bool autoSpeakReplies;
  final VoiceReadMode preferredReadMode;
  final List<VoicePresetOption> presets;
  final String activeEngineProvider;
  final String officialEngineProvider;
  final UserTtsConfigSummary userTtsConfig;

  bool isBusyFor(String messageId) =>
      activeMessageId == messageId && (isSynthesizing || isPlaying);

  bool isPlayingMessage(String messageId) =>
      activeMessageId == messageId && isPlaying;

  bool isSynthesizingMessage(String messageId) =>
      activeMessageId == messageId && isSynthesizing;

  String get activeEngineDisplayName => switch (activeEngineProvider) {
        'gemini' => 'Gemini 3.8 情感演艺 TTS',
        'openai' => '云端情感 TTS（OpenAI 兼容）',
        'fish' => 'Fish Audio 二次元声优',
        _ => '内置微软神经语音（免费开箱）',
      };

  CharacterVoicePlaybackState copyWith({
    String? activeMessageId,
    bool clearActiveMessage = false,
    String? activeCharacterId,
    bool? isSynthesizing,
    bool? isPlaying,
    String? emotionLabel,
    String? voiceLabel,
    String? provider,
    String? spokenPreview,
    String? lastError,
    String? lastNotice,
    bool? autoSpeakReplies,
    VoiceReadMode? preferredReadMode,
    List<VoicePresetOption>? presets,
    String? activeEngineProvider,
    String? officialEngineProvider,
    UserTtsConfigSummary? userTtsConfig,
  }) {
    return CharacterVoicePlaybackState(
      activeMessageId: clearActiveMessage
          ? null
          : (activeMessageId ?? this.activeMessageId),
      activeCharacterId: clearActiveMessage
          ? null
          : (activeCharacterId ?? this.activeCharacterId),
      isSynthesizing: isSynthesizing ?? this.isSynthesizing,
      isPlaying: isPlaying ?? this.isPlaying,
      emotionLabel: emotionLabel ?? this.emotionLabel,
      voiceLabel: voiceLabel ?? this.voiceLabel,
      provider: provider ?? this.provider,
      spokenPreview: spokenPreview ?? this.spokenPreview,
      lastError: lastError ?? this.lastError,
      lastNotice: lastNotice ?? this.lastNotice,
      autoSpeakReplies: autoSpeakReplies ?? this.autoSpeakReplies,
      preferredReadMode: preferredReadMode ?? this.preferredReadMode,
      presets: presets ?? this.presets,
      activeEngineProvider: activeEngineProvider ?? this.activeEngineProvider,
      officialEngineProvider:
          officialEngineProvider ?? this.officialEngineProvider,
      userTtsConfig: userTtsConfig ?? this.userTtsConfig,
    );
  }
}

class CharacterVoiceController extends Notifier<CharacterVoicePlaybackState> {
  static const _kAutoSpeak = 'moyu_voice_auto_speak_v1';
  static const _kReadMode = 'moyu_voice_read_mode_v1';

  int _requestSerial = 0;
  String? _lastAutoSpokenMessageId;
  bool _prefsLoaded = false;
  bool _disposed = false;

  @override
  CharacterVoicePlaybackState build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    Future.microtask(_loadPreferences);
    return const CharacterVoicePlaybackState();
  }

  Future<void> _loadPreferences() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final autoSpeak = sp.getBool(_kAutoSpeak) ?? false;
      final readMode = VoiceReadModeExt.fromApi(sp.getString(_kReadMode));
      if (_disposed) return;
      state = state.copyWith(
        autoSpeakReplies: autoSpeak,
        preferredReadMode: readMode,
      );
    } catch (_) {}
  }

  Future<void> setAutoSpeakReplies(bool enabled) async {
    state = state.copyWith(autoSpeakReplies: enabled, lastError: '');
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kAutoSpeak, enabled);
    } catch (_) {}
  }

  Future<void> setPreferredReadMode(VoiceReadMode mode) async {
    state = state.copyWith(preferredReadMode: mode);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kReadMode, mode.apiValue);
    } catch (_) {}
  }

  /// 从服务器同步 10 套声线原型列表与当前有效 TTS 引擎状态
  Future<void> refreshEngineStatus() async {
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final res = await TavernApiClient.instance.getJson('/api/tts/presets');
      final rawPresets = res['presets'];
      final parsedPresets = rawPresets is List && rawPresets.isNotEmpty
          ? rawPresets
              .whereType<Map<String, dynamic>>()
              .map(VoicePresetOption.fromJson)
              .toList()
          : VoicePresetOption.defaults;
      final rawUserCfg = res['userConfig'] is Map<String, dynamic>
          ? res['userConfig'] as Map<String, dynamic>
          : null;
      if (_disposed) return;
      state = state.copyWith(
        presets: parsedPresets,
        activeEngineProvider: (res['activeProvider'] ?? 'edge').toString(),
        officialEngineProvider: (res['officialProvider'] ?? 'edge').toString(),
        userTtsConfig: UserTtsConfigSummary.fromJson(rawUserCfg),
      );
    } catch (_) {}
  }

  /// 保存用户个人私有 TTS 渠道配置
  Future<String?> saveUserTtsConfig({
    required bool enabled,
    required String provider,
    required String baseUrl,
    required String apiKey,
    required String model,
    required String defaultVoice,
    bool fallbackToEdge = true,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return '请先登录正式账号后再保存云端语音引擎设置';
    }
    try {
      final res = await TavernApiClient.instance.putJson('/api/tts/user-config', {
        'enabled': enabled,
        'provider': provider,
        'baseUrl': baseUrl.trim(),
        'apiKey': apiKey.trim(),
        'model': model.trim(),
        'defaultVoice': defaultVoice.trim(),
        'fallbackToEdge': fallbackToEdge,
      });
      final rawUserCfg = res['userConfig'] is Map<String, dynamic>
          ? res['userConfig'] as Map<String, dynamic>
          : null;
      state = state.copyWith(
        activeEngineProvider:
            (res['activeProvider'] ?? state.activeEngineProvider).toString(),
        userTtsConfig: UserTtsConfigSummary.fromJson(rawUserCfg),
      );
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '保存语音引擎失败：$e';
    }
  }

  /// 为指定角色保存专属声线与演戏风格（返回错误信息或 null 表示成功）
  Future<String?> saveCharacterVoice({
    required String characterId,
    required CharacterVoiceConfig voiceConfig,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return null;
    }
    try {
      await TavernApiClient.instance.putJson(
        '/api/tts/character/$characterId/voice',
        voiceConfig.toJson(),
      );
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '保存角色声线失败：$e';
    }
  }

  /// 停止当前正在合成或播放的任何角色配音
  Future<void> stop() async {
    _requestSerial += 1;
    await TtsAudioPlayer.instance.stop();
    if (_disposed) return;
    state = state.copyWith(
      clearActiveMessage: true,
      isSynthesizing: false,
      isPlaying: false,
      emotionLabel: '',
      spokenPreview: '',
      lastError: '',
      lastNotice: '',
    );
  }

  /// 在页面 dispose 生命周期安全停播（立即静音，延迟到微任务并在 provider 存活时才更新状态，避免 Riverpod dispose 冲突）
  void stopOnLeaveRoom() {
    _requestSerial += 1;
    unawaited(TtsAudioPlayer.instance.stop());
    Future.microtask(() {
      if (_disposed) return;
      if (state.isSynthesizing || state.isPlaying || state.activeMessageId != null) {
        state = state.copyWith(
          clearActiveMessage: true,
          isSynthesizing: false,
          isPlaying: false,
          emotionLabel: '',
          spokenPreview: '',
          lastError: '',
          lastNotice: '',
        );
      }
    });
  }

  /// 点击聊天室消息旁的播放按钮：若正在播该消息则停播，否则提取台词并深情演播
  Future<void> toggleSpeakMessage({
    required String messageId,
    required String rawText,
    required CharacterCardModel character,
    VoiceReadMode? overrideMode,
  }) async {
    if (state.isBusyFor(messageId)) {
      await stop();
      return;
    }
    await _synthesizeAndPlay(
      messageId: messageId,
      rawText: rawText,
      character: character,
      mode: overrideMode ?? state.preferredReadMode,
    );
  }

  /// 剧情生成完成后的自动演播钩子（仅当玩家开启「自动朗读」且该消息未播过时自动发声）
  Future<void> autoSpeakIfEnabled({
    required String messageId,
    required String rawText,
    required CharacterCardModel character,
  }) async {
    if (!state.autoSpeakReplies) return;
    if (rawText.trim().isEmpty) return;
    if (_lastAutoSpokenMessageId == messageId) return;
    _lastAutoSpokenMessageId = messageId;
    await _synthesizeAndPlay(
      messageId: messageId,
      rawText: rawText,
      character: character,
      mode: state.preferredReadMode,
    );
  }

  /// 试听指定声线原型或角色当前演戏风格
  Future<String?> auditionVoice({
    required CharacterVoiceConfig voiceConfig,
    String? sampleText,
  }) async {
    final presetId = voiceConfig.voicePresetId.trim().isEmpty
        ? 'sakura_genki'
        : voiceConfig.voicePresetId.trim();
    final msgId = '__audition_$presetId';
    if (state.isBusyFor(msgId)) {
      await stop();
      return null;
    }
    final serial = ++_requestSerial;
    await TtsAudioPlayer.instance.stop();
    state = state.copyWith(
      activeMessageId: msgId,
      activeCharacterId: '__audition__',
      isSynthesizing: true,
      isPlaying: false,
      emotionLabel: '🎙️ 准备试听',
      voiceLabel: VoicePresetOption.byId(presetId).label,
      lastError: '',
      lastNotice: '',
    );

    if (!TavernApiClient.instance.hasToken) {
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: '请先登录正式账号后体验角色情感配音试听',
      );
      return state.lastError;
    }

    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/tts/audition',
        {
          'voicePresetId': presetId,
          'customVoiceId': voiceConfig.customVoiceId,
          'actingStyle': voiceConfig.actingStyle,
          'speed': voiceConfig.speed,
          if (sampleText != null && sampleText.trim().isNotEmpty)
            'sampleText': sampleText.trim(),
        },
        timeout: const Duration(seconds: 65),
      );
      if (serial != _requestSerial) return null;
      await _startPlaybackFromResponse(
        serial: serial,
        messageId: msgId,
        characterId: '__audition__',
        res: res,
        speed: voiceConfig.speed,
      );
      return null;
    } on ApiException catch (e) {
      if (serial != _requestSerial) return null;
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: e.message,
      );
      return e.message;
    } catch (e) {
      if (serial != _requestSerial) return null;
      final msg = '试听合成失败：$e';
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: msg,
      );
      return msg;
    }
  }

  Future<void> _synthesizeAndPlay({
    required String messageId,
    required String rawText,
    required CharacterCardModel character,
    required VoiceReadMode mode,
  }) async {
    final serial = ++_requestSerial;
    await TtsAudioPlayer.instance.stop();
    final effectiveVoice = character.effectiveVoiceConfig;
    final presetOpt = VoicePresetOption.byId(effectiveVoice.voicePresetId);

    state = state.copyWith(
      activeMessageId: messageId,
      activeCharacterId: character.id,
      isSynthesizing: true,
      isPlaying: false,
      emotionLabel: '🎙️ 导演配音中…',
      voiceLabel: presetOpt.label,
      lastError: '',
      lastNotice: '',
    );

    if (!TavernApiClient.instance.hasToken) {
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: '请先登录正式账号后开启角色有声演绎',
      );
      return;
    }

    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/tts/synthesize',
        {
          'text': rawText,
          'characterId': character.id,
          'characterName': character.name,
          'characterPersona': character.systemPersona,
          'mode': mode.apiValue,
          'voiceConfig': effectiveVoice.toJson(),
        },
        timeout: const Duration(seconds: 70),
      );
      if (serial != _requestSerial) return;
      await _startPlaybackFromResponse(
        serial: serial,
        messageId: messageId,
        characterId: character.id,
        res: res,
        speed: effectiveVoice.speed,
      );
    } on ApiException catch (e) {
      if (serial != _requestSerial) return;
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: e.message,
      );
    } catch (e) {
      if (serial != _requestSerial) return;
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: '角色配音生成失败：$e',
      );
    }
  }

  Future<void> _startPlaybackFromResponse({
    required int serial,
    required String messageId,
    required String characterId,
    required Map<String, dynamic> res,
    required double speed,
  }) async {
    final relUrl = (res['audioUrl'] ?? '').toString().trim();
    if (relUrl.isEmpty) {
      state = state.copyWith(
        clearActiveMessage: true,
        isSynthesizing: false,
        isPlaying: false,
        lastError: '服务器未返回可播放的音频地址',
      );
      return;
    }
    final fullUrl = relUrl.startsWith('http://') || relUrl.startsWith('https://')
        ? relUrl
        : '${TavernApiClient.instance.baseUrl}$relUrl';
    final emotionLabel = (res['emotionLabel'] ?? '🎙️ 沉浸演绎').toString();
    final voiceLabel = (res['voiceLabel'] ?? state.voiceLabel).toString();
    final provider = (res['provider'] ?? 'edge').toString();
    final spoken = (res['spokenText'] ?? '').toString();
    final notice = (res['fallbackNotice'] ?? '').toString();
    final durationEst = (res['durationEstimateSec'] as num?)?.toInt() ?? 6;

    state = state.copyWith(
      activeMessageId: messageId,
      activeCharacterId: characterId,
      isSynthesizing: false,
      isPlaying: true,
      emotionLabel: emotionLabel,
      voiceLabel: voiceLabel,
      provider: provider,
      spokenPreview: spoken,
      lastNotice: notice,
      lastError: '',
    );

    await TtsAudioPlayer.instance.playUrl(
      url: fullUrl,
      // 注意：Edge-TTS 与 OpenAI 已在合成期融入语速，仅对 Gemini / 额外微调使用原生 1.0 倍速避免双重加速
      speed: provider == 'gemini' ? speed : 1.0,
      fallbackDurationSec: durationEst,
      onCompleted: () {
        if (serial != _requestSerial || _disposed) return;
        state = state.copyWith(
          clearActiveMessage: true,
          isSynthesizing: false,
          isPlaying: false,
        );
      },
      onError: (errMsg) {
        if (serial != _requestSerial || _disposed) return;
        state = state.copyWith(
          clearActiveMessage: true,
          isSynthesizing: false,
          isPlaying: false,
          lastError: errMsg,
        );
      },
    );
  }
}

final characterVoiceProvider =
    NotifierProvider<CharacterVoiceController, CharacterVoicePlaybackState>(
  CharacterVoiceController.new,
);
