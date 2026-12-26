import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../network/tavern_api_client.dart';
import '../../features/auth/presentation/auth_controller.dart';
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
    this.travelerVoicePresetId = '',
    this.customVoiceId = '',
    this.actingStyle = '',
    this.readMode = VoiceReadMode.dialogueOnly,
    this.speed = 1.0,
  });

  static const CharacterVoiceConfig empty = CharacterVoiceConfig();

  final String voicePresetId;
  final String travelerVoicePresetId;
  final String customVoiceId;
  final String actingStyle;
  final VoiceReadMode readMode;
  final double speed;

  bool get isCustomized =>
      voicePresetId.trim().isNotEmpty ||
      travelerVoicePresetId.trim().isNotEmpty ||
      customVoiceId.trim().isNotEmpty ||
      actingStyle.trim().isNotEmpty ||
      speed != 1.0 ||
      readMode != VoiceReadMode.dialogueOnly;

  factory CharacterVoiceConfig.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return CharacterVoiceConfig.empty;
    final rawSpeed = (json['speed'] as num?)?.toDouble() ?? 1.0;
    return CharacterVoiceConfig(
      voicePresetId: (json['voicePresetId'] ?? '').toString().trim(),
      travelerVoicePresetId:
          (json['travelerVoicePresetId'] ?? '').toString().trim(),
      customVoiceId: (json['customVoiceId'] ?? '').toString().trim(),
      actingStyle: (json['actingStyle'] ?? '').toString().trim(),
      readMode: VoiceReadModeExt.fromApi(json['readMode']?.toString()),
      speed: rawSpeed.clamp(0.75, 1.35),
    );
  }

  Map<String, dynamic> toJson() => {
        'voicePresetId': voicePresetId,
        'travelerVoicePresetId': travelerVoicePresetId,
        'customVoiceId': customVoiceId,
        'actingStyle': actingStyle,
        'readMode': readMode.apiValue,
        'speed': double.parse(speed.clamp(0.75, 1.35).toStringAsFixed(2)),
      };

  CharacterVoiceConfig copyWith({
    String? voicePresetId,
    String? travelerVoicePresetId,
    String? customVoiceId,
    String? actingStyle,
    VoiceReadMode? readMode,
    double? speed,
  }) {
    return CharacterVoiceConfig(
      voicePresetId: voicePresetId ?? this.voicePresetId,
      travelerVoicePresetId:
          travelerVoicePresetId ?? this.travelerVoicePresetId,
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

/// 查询上游配音接口后返回的可勾选配音模型候选项
@immutable
class TtsModelQueryOption {
  const TtsModelQueryOption({
    required this.id,
    this.label = '',
    this.recommended = false,
    this.defaultVoice = '',
  });

  final String id;
  final String label;
  final bool recommended;
  final String defaultVoice;

  String get displayLabel => label.trim().isEmpty ? id : label.trim();

  factory TtsModelQueryOption.fromJson(Map<String, dynamic> j) {
    final id = (j['id'] ?? '').toString().trim();
    return TtsModelQueryOption(
      id: id,
      label: (j['label'] ?? id).toString().trim(),
      recommended: j['recommended'] == true,
      defaultVoice: (j['defaultVoice'] ?? '').toString().trim(),
    );
  }
}

/// 玩家已保存的个人配音大模型条目（支持独立启用/关闭、一键切换与删除）
@immutable
class SavedTtsModelItem {
  const SavedTtsModelItem({
    required this.id,
    required this.label,
    required this.provider,
    required this.baseUrl,
    required this.model,
    this.defaultVoice = '',
    this.fallbackToEdge = true,
    this.hasApiKey = false,
    this.apiKeyMasked = '',
    this.enabled = true,
    this.isActive = false,
  });

  final String id;
  final String label;
  final String provider;
  final String baseUrl;
  final String model;
  final String defaultVoice;
  final bool fallbackToEdge;
  final bool hasApiKey;
  final String apiKeyMasked;
  final bool enabled;
  final bool isActive;

  String get providerDisplayName => switch (provider) {
        'gemini' => 'Gemini 情感配音',
        'openai' => 'OpenAI 兼容 TTS',
        'fish' => 'Fish Audio 声优',
        _ => '微软神经语音',
      };

  String get hostSummary {
    final clean = baseUrl.trim();
    if (clean.isEmpty) return providerDisplayName;
    final uri = Uri.tryParse(clean);
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return clean;
  }

  factory SavedTtsModelItem.fromJson(Map<String, dynamic> j) {
    final model = (j['model'] ?? '').toString().trim();
    final label = (j['label'] ?? model).toString().trim();
    return SavedTtsModelItem(
      id: (j['id'] ?? '').toString().trim(),
      label: label.isEmpty ? model : label,
      provider: (j['provider'] ?? 'openai').toString().trim().toLowerCase(),
      baseUrl: (j['baseUrl'] ?? '').toString().trim(),
      model: model,
      defaultVoice: (j['defaultVoice'] ?? '').toString().trim(),
      fallbackToEdge: j['fallbackToEdge'] != false,
      hasApiKey: j['hasApiKey'] == true,
      apiKeyMasked: (j['apiKeyMasked'] ?? '').toString().trim(),
      enabled: j['enabled'] != false,
      isActive: j['isActive'] == true,
    );
  }

  SavedTtsModelItem copyWith({
    String? label,
    String? provider,
    String? baseUrl,
    String? model,
    String? defaultVoice,
    bool? fallbackToEdge,
    bool? hasApiKey,
    String? apiKeyMasked,
    bool? enabled,
    bool? isActive,
  }) {
    return SavedTtsModelItem(
      id: id,
      label: label ?? this.label,
      provider: provider ?? this.provider,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      defaultVoice: defaultVoice ?? this.defaultVoice,
      fallbackToEdge: fallbackToEdge ?? this.fallbackToEdge,
      hasApiKey: hasApiKey ?? this.hasApiKey,
      apiKeyMasked: apiKeyMasked ?? this.apiKeyMasked,
      enabled: enabled ?? this.enabled,
      isActive: isActive ?? this.isActive,
    );
  }
}

/// 系统永久内置/站长全局兜底配音模型条目（所有人永久显示、不可删除，个人 Key 失效时可一键切回）
@immutable
class BuiltinTtsModelItem {
  const BuiltinTtsModelItem({
    required this.id,
    required this.target,
    required this.label,
    required this.provider,
    required this.model,
    this.badge = '免费永久兜底',
    this.description = '',
    this.isActive = false,
  });

  static const String freeEdgeId = '__edge_free__';
  static const String officialId = '__official_default__';

  static const BuiltinTtsModelItem freeEdgeDefault = BuiltinTtsModelItem(
    id: freeEdgeId,
    target: 'edge',
    label: '微软神经语音（免费永久兜底）',
    provider: 'edge',
    model: 'edge-neural',
    badge: '免费永久兜底',
    description: '免 Key 开箱即用，支持 10 套二次元男女声线，个人配音 Key 失效时可一键切回保底',
    isActive: true,
  );

  final String id;
  final String target; // 'edge' | 'official'
  final String label;
  final String provider;
  final String model;
  final String badge;
  final String description;
  final bool isActive;

  factory BuiltinTtsModelItem.fromJson(Map<String, dynamic> j) {
    final target = (j['target'] ?? 'edge').toString().trim();
    return BuiltinTtsModelItem(
      id: (j['id'] ?? (target == 'official' ? officialId : freeEdgeId))
          .toString()
          .trim(),
      target: target.isEmpty ? 'edge' : target,
      label: (j['label'] ?? '微软神经语音（免费永久兜底）').toString().trim(),
      provider: (j['provider'] ?? 'edge').toString().trim(),
      model: (j['model'] ?? 'edge-neural').toString().trim(),
      badge: (j['badge'] ?? '免费永久兜底').toString().trim(),
      description: (j['description'] ?? '').toString().trim(),
      isActive: j['isActive'] == true,
    );
  }

  BuiltinTtsModelItem copyWith({bool? isActive}) {
    return BuiltinTtsModelItem(
      id: id,
      target: target,
      label: label,
      provider: provider,
      model: model,
      badge: badge,
      description: description,
      isActive: isActive ?? this.isActive,
    );
  }
}

/// TTS 音源库单条音色元数据（统一兼容 OpenAI / CosyVoice2 / Gemini / Fish Audio / Edge 与个人收藏）
@immutable
class TtsVoiceLibraryItem {
  const TtsVoiceLibraryItem({
    required this.voiceId,
    required this.name,
    required this.provider,
    this.gender = 'all',
    this.badge = '',
    this.description = '',
    this.tags = const [],
    this.source = 'builtin',
    this.modelHint = '',
    this.isFavorite = false,
    this.favoriteId = '',
  });

  final String voiceId;
  final String name;
  final String provider; // 'openai' | 'gemini' | 'fish' | 'edge'
  final String gender; // 'female' | 'male' | 'all'
  final String badge;
  final String description;
  final List<String> tags;
  final String source; // 'favorite' | 'upstream_mine' | 'upstream_community' | 'upstream' | 'builtin'
  final String modelHint;
  final bool isFavorite;
  final String favoriteId;

  bool get isUpstream =>
      source == 'upstream' ||
      source == 'upstream_mine' ||
      source == 'upstream_community';

  String get shortLabel {
    final idx = name.indexOf('·');
    if (idx > 0) {
      return name.substring(0, idx).trim();
    }
    return name.length > 12 ? '${name.substring(0, 12)}…' : name;
  }

  factory TtsVoiceLibraryItem.fromJson(Map<String, dynamic> j) {
    final rawTags = j['tags'];
    return TtsVoiceLibraryItem(
      voiceId: (j['voiceId'] ?? j['id'] ?? '').toString().trim(),
      name: (j['name'] ?? j['voiceId'] ?? '').toString().trim(),
      provider: (j['provider'] ?? 'openai').toString().trim().toLowerCase(),
      gender: (j['gender'] ?? 'all').toString().trim().toLowerCase(),
      badge: (j['badge'] ?? '').toString().trim(),
      description: (j['description'] ?? '').toString().trim(),
      tags: rawTags is List
          ? rawTags
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList()
          : const [],
      source: (j['source'] ?? 'builtin').toString().trim(),
      modelHint: (j['modelHint'] ?? '').toString().trim(),
      isFavorite: j['isFavorite'] == true || j['source'] == 'favorite',
      favoriteId: (j['favoriteId'] ?? '').toString().trim(),
    );
  }

  Map<String, dynamic> toSaveFavoriteJson() => {
        'voiceId': voiceId,
        'name': name,
        'provider': provider,
        'gender': gender,
        'badge': badge.isEmpty ? '我的收藏' : badge,
        'description': description,
        'modelHint': modelHint,
        'tags': tags,
      };

  TtsVoiceLibraryItem copyWith({
    String? name,
    String? gender,
    String? badge,
    String? description,
    List<String>? tags,
    String? source,
    String? modelHint,
    bool? isFavorite,
    String? favoriteId,
  }) {
    return TtsVoiceLibraryItem(
      voiceId: voiceId,
      name: name ?? this.name,
      provider: provider,
      gender: gender ?? this.gender,
      badge: badge ?? this.badge,
      description: description ?? this.description,
      tags: tags ?? this.tags,
      source: source ?? this.source,
      modelHint: modelHint ?? this.modelHint,
      isFavorite: isFavorite ?? this.isFavorite,
      favoriteId: favoriteId ?? this.favoriteId,
    );
  }

  static const List<TtsVoiceLibraryItem> _openAiBuiltins = [
    TtsVoiceLibraryItem(voiceId: 'nova', name: 'Nova · 清甜少女', provider: 'openai', gender: 'female', badge: '甜美活泼', description: '明亮清甜、自然有活力的女声，适合元气少女与日常剧情', tags: ['少女', '甜美']),
    TtsVoiceLibraryItem(voiceId: 'shimmer', name: 'Shimmer · 丝绒御姐', provider: 'openai', gender: 'female', badge: '温柔优雅', description: '柔和温润带丝绒质感的成熟女声，适合御姐与柔情独白', tags: ['御姐', '温柔']),
    TtsVoiceLibraryItem(voiceId: 'coral', name: 'Coral · 灵动娇俏', provider: 'openai', gender: 'female', badge: '灵动反差', description: '清晰明朗、情感起伏丰富的青年女声，适合傲娇与活泼角色', tags: ['少女', '灵动']),
    TtsVoiceLibraryItem(voiceId: 'sage', name: 'Sage · 清冷知性', provider: 'openai', gender: 'female', badge: '冷艳克制', description: '克制冷静、咬字清晰的知性女声，适合高冷学姐与冰山美人', tags: ['清冷', '知性']),
    TtsVoiceLibraryItem(voiceId: 'alloy', name: 'Alloy · 柔和治愈', provider: 'openai', gender: 'female', badge: '柔声安抚', description: '中性均衡、亲和安抚的轻柔声线，适合大姐姐与陪伴角色', tags: ['治愈', '均衡']),
    TtsVoiceLibraryItem(voiceId: 'ballad', name: 'Ballad · 抒情叙事', provider: 'openai', gender: 'female', badge: '有声剧感', description: '温柔抒情且极具讲故事氛围的细腻声线，适合长篇情感剧', tags: ['抒情', '旁白']),
    TtsVoiceLibraryItem(voiceId: 'echo', name: 'Echo · 清润公子', provider: 'openai', gender: 'male', badge: '温雅青年', description: '清润舒缓、文雅温和的青年男声，适合古风公子与温柔学长', tags: ['青年', '温雅']),
    TtsVoiceLibraryItem(voiceId: 'onyx', name: 'Onyx · 低沉公爵', provider: 'openai', gender: 'male', badge: '磁性低音', description: '低沉醇厚、自带贵族压迫与宠溺磁性的成熟男声', tags: ['低沉', '公爵']),
    TtsVoiceLibraryItem(voiceId: 'ash', name: 'Ash · 阳光少年', provider: 'openai', gender: 'male', badge: '清爽澄澈', description: '爽朗真诚、干净明快的少年青年男声，适合校园与热血旅伴', tags: ['少年', '阳光']),
    TtsVoiceLibraryItem(voiceId: 'fable', name: 'Fable · 戏谑反派', provider: 'openai', gender: 'male', badge: '戏剧张力', description: '带戏谑表现力与舞台剧张力的特色声线，适合腹黑与反派', tags: ['腹黑', '戏剧']),
    TtsVoiceLibraryItem(voiceId: 'verse', name: 'Verse · 沉稳朗诵', provider: 'openai', gender: 'male', badge: '磁性旁白', description: '自然平稳、吐字饱满的男声，适合沉浸式旁白与剧情解说', tags: ['旁白', '沉稳']),
  ];

  static const List<TtsVoiceLibraryItem> _geminiBuiltins = [
    TtsVoiceLibraryItem(voiceId: 'Aoede', name: 'Aoede · 清亮乐音少女', provider: 'gemini', gender: 'female', badge: '明澈动听', description: 'Gemini 热门首选女声，音色明快自然且情感细腻', tags: ['少女', '推荐']),
    TtsVoiceLibraryItem(voiceId: 'Zephyr', name: 'Zephyr · 元气微风少女', provider: 'gemini', gender: 'female', badge: '元气甜美', description: '轻快充满活力的少女声线，笑意与尾音极有感染力', tags: ['元气', '少女']),
    TtsVoiceLibraryItem(voiceId: 'Kore', name: 'Kore · 魅惑坚定御姐', provider: 'gemini', gender: 'female', badge: '御姐质感', description: '从容有气场的成熟女声，适合女王、老板娘与神秘角色', tags: ['御姐', '魅惑']),
    TtsVoiceLibraryItem(voiceId: 'Leda', name: 'Leda · 娇俏傲娇学妹', provider: 'gemini', gender: 'female', badge: '青春灵动', description: '青春清脆、带娇嗔反差感的动漫少女声线', tags: ['傲娇', '青春']),
    TtsVoiceLibraryItem(voiceId: 'Vindemiatrix', name: 'Vindemiatrix · 清冷白月光', provider: 'gemini', gender: 'female', badge: '清冽优雅', description: '温柔而克制的清冷女声，高贵优雅富有距离美', tags: ['清冷', '优雅']),
    TtsVoiceLibraryItem(voiceId: 'Achernar', name: 'Achernar · 温柔治愈姐姐', provider: 'gemini', gender: 'female', badge: '柔声安抚', description: '软糯柔和的大姐姐声线，安抚力与陪伴感极强', tags: ['治愈', '温柔']),
    TtsVoiceLibraryItem(voiceId: 'Despina', name: 'Despina · 幽夜空灵魔女', provider: 'gemini', gender: 'female', badge: '神秘气声', description: '顺滑带气声张力的神秘空灵声线，适合奇幻与秘境角色', tags: ['神秘', '气声']),
    TtsVoiceLibraryItem(voiceId: 'Callirrhoe', name: 'Callirrhoe · 随和温婉女声', provider: 'gemini', gender: 'female', badge: '自然亲切', description: '轻松随和、仿佛邻家伙伴般自然舒适的青年女声', tags: ['自然', '温婉']),
    TtsVoiceLibraryItem(voiceId: 'Autonoe', name: 'Autonoe · 明媚阳光女声', provider: 'gemini', gender: 'female', badge: '明亮开朗', description: '清亮阳光、正能量满满的活力女声', tags: ['阳光', '活力']),
    TtsVoiceLibraryItem(voiceId: 'Laomedeia', name: 'Laomedeia · 俏皮活泼女声', provider: 'gemini', gender: 'female', badge: '俏皮轻快', description: '语调上扬俏皮，适合古灵精怪与轻喜剧角色', tags: ['俏皮', '轻快']),
    TtsVoiceLibraryItem(voiceId: 'Erinome', name: 'Erinome · 清澈叙事女声', provider: 'gemini', gender: 'female', badge: '吐字清晰', description: '字正腔圆、清澈稳定的女声，适合长文朗读与旁白', tags: ['清晰', '旁白']),
    TtsVoiceLibraryItem(voiceId: 'Sulafat', name: 'Sulafat · 暖心温柔大姐', provider: 'gemini', gender: 'female', badge: '温暖厚实', description: '温暖松弛、极具包容感的成熟温柔女声', tags: ['温暖', '治愈']),
    TtsVoiceLibraryItem(voiceId: 'Puck', name: 'Puck · 阳光爽朗少年', provider: 'gemini', gender: 'male', badge: '明快少年', description: '充满少年气与笑意的活力男声，适合校园学长与冒险旅伴', tags: ['少年', '阳光']),
    TtsVoiceLibraryItem(voiceId: 'Charon', name: 'Charon · 低沉禁欲公爵', provider: 'gemini', gender: 'male', badge: '磁性低沉', description: '低沉稳重、极具贵族磁性的成熟男声', tags: ['低沉', '公爵']),
    TtsVoiceLibraryItem(voiceId: 'Algieba', name: 'Algieba · 清润古风公子', provider: 'gemini', gender: 'male', badge: '温润清雅', description: '顺滑温雅、带书卷清润感与温柔气韵的青年男声', tags: ['公子', '温雅']),
    TtsVoiceLibraryItem(voiceId: 'Fenrir', name: 'Fenrir · 腹黑戏谑男声', provider: 'gemini', gender: 'male', badge: '张力十足', description: '富有激情与戏谑锋芒的男声，适合反派与危险迷人角色', tags: ['腹黑', '张力']),
    TtsVoiceLibraryItem(voiceId: 'Orus', name: 'Orus · 沉稳果断青年', provider: 'gemini', gender: 'male', badge: '冷静可靠', description: '坚定干练、充满安全感的骑士/教官风男声', tags: ['沉稳', '可靠']),
    TtsVoiceLibraryItem(voiceId: 'Enceladus', name: 'Enceladus · 气声低语男声', provider: 'gemini', gender: 'male', badge: '轻柔气声', description: '贴耳气声感强的温柔低语男声，沉浸陪伴体验极佳', tags: ['气声', '耳语']),
    TtsVoiceLibraryItem(voiceId: 'Iapetus', name: 'Iapetus · 清朗播音男声', provider: 'gemini', gender: 'male', badge: '清朗标准', description: '干净通透、吐字清晰的青年男声，适合旁白与正剧', tags: ['清朗', '旁白']),
    TtsVoiceLibraryItem(voiceId: 'Umbriel', name: 'Umbriel · 慵懒随性男声', provider: 'gemini', gender: 'male', badge: '慵懒松弛', description: '漫不经心又柔和松弛的慵懒青年男声', tags: ['慵懒', '随性']),
  ];

  static const List<TtsVoiceLibraryItem> _edgeBuiltins = [
    TtsVoiceLibraryItem(voiceId: 'zh-CN-XiaoyiNeural', name: '晓伊 · 元气樱音少女', provider: 'edge', gender: 'female', badge: '免费神经语音', description: '清甜活泼的普通话少女声线，演绎二次元萌系角色自然讨喜', tags: ['中文', '少女']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-XiaoxiaoNeural', name: '晓晓 · 温润自然女声', provider: 'edge', gender: 'female', badge: '免费神经语音', description: '微软经典高表现力中文女声，适配御姐、温柔与长文朗读', tags: ['中文', '通用']),
    TtsVoiceLibraryItem(voiceId: 'zh-TW-HsiaoChenNeural', name: '晓臻 · 娇俏软萌女声', provider: 'edge', gender: 'female', badge: '湾湾甜声', description: '软糯灵动带点娇嗔尾音的台湾腔少女声线，傲娇反差感强', tags: ['台湾腔', '娇俏']),
    TtsVoiceLibraryItem(voiceId: 'zh-TW-HsiaoYuNeural', name: '晓雨 · 清冷雅致女声', provider: 'edge', gender: 'female', badge: '清冽优雅', description: '语调克制淡雅、吐字轻柔的清冷白月光女声', tags: ['台湾腔', '清冷']),
    TtsVoiceLibraryItem(voiceId: 'zh-HK-HiuGaaiNeural', name: '晓佳 · 清脆粤语女声', provider: 'edge', gender: 'female', badge: '粤语声线', description: '清脆明快的港风粤语女声', tags: ['粤语', '清脆']),
    TtsVoiceLibraryItem(voiceId: 'zh-HK-HiuMaanNeural', name: '晓曼 · 温婉粤语女声', provider: 'edge', gender: 'female', badge: '粤语声线', description: '温柔知性的港风粤语女声', tags: ['粤语', '温柔']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-liaoning-XiaobeiNeural', name: '晓北 · 东北爽朗女声', provider: 'edge', gender: 'female', badge: '特色方言', description: '接地气、幽默爽朗的东北口音中文女声', tags: ['东北话', '趣味']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-shaanxi-XiaoniNeural', name: '晓妮 · 陕北清脆女声', provider: 'edge', gender: 'female', badge: '特色方言', description: '清亮独特的陕西特色风味中文女声', tags: ['陕西话', '趣味']),
    TtsVoiceLibraryItem(voiceId: 'en-US-AvaMultilingualNeural', name: 'Ava · 温柔多语大姐姐', provider: 'edge', gender: 'female', badge: '中英多语', description: '流利自然的跨语种温柔大姐姐声线，中英文混读极顺滑', tags: ['多语', '温柔']),
    TtsVoiceLibraryItem(voiceId: 'en-US-EmmaMultilingualNeural', name: 'Emma · 空灵轻柔女声', provider: 'edge', gender: 'female', badge: '中英多语', description: '轻柔空灵的多语女声，适合奇幻秘境与轻声低语', tags: ['多语', '空灵']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-YunxiNeural', name: '云希 · 清润古风公子', provider: 'edge', gender: 'male', badge: '免费神经语音', description: '人气超高的温润清朗青年男声，古风公子与温柔男主首选', tags: ['中文', '公子']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-YunjianNeural', name: '云健 · 低沉磁性公爵', provider: 'edge', gender: 'male', badge: '免费神经语音', description: '低沉浑厚、磁性十足的成熟男声，霸总/公爵/旁白极佳', tags: ['中文', '低沉']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-YunyangNeural', name: '云扬 · 阳光清朗青年', provider: 'edge', gender: 'male', badge: '免费神经语音', description: '干净大气、吐字标准的阳光播音男声', tags: ['中文', '阳光']),
    TtsVoiceLibraryItem(voiceId: 'zh-CN-YunxiaNeural', name: '云夏 · 俏皮灵动少年', provider: 'edge', gender: 'male', badge: '免费神经语音', description: '清脆灵动、带点顽皮少年感的轻快男声', tags: ['中文', '少年']),
    TtsVoiceLibraryItem(voiceId: 'zh-TW-YunJheNeural', name: '云哲 · 温柔湾湾男声', provider: 'edge', gender: 'male', badge: '湾湾暖男', description: '语气温柔体贴的台湾腔青年男声', tags: ['台湾腔', '温柔']),
    TtsVoiceLibraryItem(voiceId: 'zh-HK-WanLungNeural', name: '云龙 · 磁性粤语男声', provider: 'edge', gender: 'male', badge: '粤语声线', description: '沉稳磁性的港风粤语男声', tags: ['粤语', '磁性']),
  ];

  static bool isCosyVoiceOrSiliconFlow({String baseUrl = '', String model = ''}) {
    final b = baseUrl.toLowerCase();
    final m = model.toLowerCase();
    return b.contains('siliconflow') ||
        m.contains('cosyvoice') ||
        m.contains('indextts') ||
        m.contains('moss-ttsd') ||
        m.contains('fish-speech');
  }

  /// 本地零延迟预置音源库（支持自动识别硅基流动 CosyVoice2 并组装 model:voice 格式）
  static List<TtsVoiceLibraryItem> localCatalogFor(
    String provider, {
    String model = '',
    String baseUrl = '',
    List<TtsVoiceLibraryItem> favorites = const [],
  }) {
    final p = provider.trim().toLowerCase();
    final favById = <String, TtsVoiceLibraryItem>{
      for (final f in favorites)
        if (f.provider == p) f.voiceId: f,
    };

    final list = <TtsVoiceLibraryItem>[];
    final seen = <String>{};

    void push(TtsVoiceLibraryItem item) {
      if (item.voiceId.isEmpty || seen.contains(item.voiceId)) return;
      seen.add(item.voiceId);
      final fav = favById[item.voiceId];
      list.add(
        fav != null
            ? item.copyWith(isFavorite: true, favoriteId: fav.favoriteId)
            : item,
      );
    }

    for (final f in favorites) {
      if (f.provider == p) push(f);
    }

    if (p == 'gemini') {
      for (final item in _geminiBuiltins) {
        push(item);
      }
      return list;
    }
    if (p == 'edge') {
      for (final item in _edgeBuiltins) {
        push(item);
      }
      return list;
    }
    if (p == 'openai') {
      if (isCosyVoiceOrSiliconFlow(baseUrl: baseUrl, model: model)) {
        final lowM = model.toLowerCase();
        final prefix = (lowM.contains('cosyvoice') ||
                lowM.contains('indextts') ||
                lowM.contains('moss'))
            ? model.trim()
            : 'FunAudioLLM/CosyVoice2-0.5B';
        const cosySeeds = [
          ('anna', 'Anna · 沉稳御姐', 'female', '硅基流动 CosyVoice2 官方沉稳知性中文女声'),
          ('bella', 'Bella · 元气少女', 'female', '硅基流动 CosyVoice2 官方灵动激情中文少女声线'),
          ('claire', 'Claire · 温柔治愈', 'female', '硅基流动 CosyVoice2 官方温柔绵软中文大姐姐声线'),
          ('diana', 'Diana · 欢快甜妹', 'female', '硅基流动 CosyVoice2 官方欢快甜美中文女声'),
          ('alex', 'Alex · 沉稳青年', 'male', '硅基流动 CosyVoice2 官方沉稳干净中文男声'),
          ('benjamin', 'Benjamin · 低沉磁性', 'male', '硅基流动 CosyVoice2 官方低沉深邃中文公爵男声'),
          ('charles', 'Charles · 磁雅公子', 'male', '硅基流动 CosyVoice2 官方磁性清雅中文青年男声'),
          ('david', 'David · 阳光少年', 'male', '硅基流动 CosyVoice2 官方欢快爽朗中文少年男声'),
        ];
        for (final s in cosySeeds) {
          push(
            TtsVoiceLibraryItem(
              voiceId: '$prefix:${s.$1}',
              name: s.$2,
              provider: 'openai',
              gender: s.$3,
              badge: 'CosyVoice',
              description: s.$4,
              tags: const ['中文', 'CosyVoice'],
              modelHint: prefix,
            ),
          );
        }
      }
      for (final item in _openAiBuiltins) {
        push(item);
      }
      return list;
    }
    return list;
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
    this.resolvedVoiceId = '',
    this.usedFallback = false,
    this.autoSpeakReplies = false,
    this.preferredReadMode = VoiceReadMode.dialogueOnly,
    this.presets = VoicePresetOption.defaults,
    this.activeEngineProvider = 'edge',
    this.activeEngineModel = 'edge-neural',
    this.configSource = 'edge',
    this.officialEngineProvider = 'edge',
    this.userTtsConfig = const UserTtsConfigSummary(),
    this.savedTtsModels = const [],
    this.builtinTtsModels = const [BuiltinTtsModelItem.freeEdgeDefault],
    this.activeTtsModelId = '',
    this.favoriteVoices = const [],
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
  final String resolvedVoiceId;
  final bool usedFallback;
  final bool autoSpeakReplies;
  final VoiceReadMode preferredReadMode;
  final List<VoicePresetOption> presets;
  final String activeEngineProvider;
  final String activeEngineModel;
  final String configSource;
  final String officialEngineProvider;
  final UserTtsConfigSummary userTtsConfig;
  final List<SavedTtsModelItem> savedTtsModels;
  final List<BuiltinTtsModelItem> builtinTtsModels;
  final String activeTtsModelId;
  final List<TtsVoiceLibraryItem> favoriteVoices;

  List<SavedTtsModelItem> get enabledSavedTtsModels =>
      savedTtsModels.where((m) => m.enabled).toList(growable: false);

  SavedTtsModelItem? get activeSavedTtsModel {
    if (activeTtsModelId == BuiltinTtsModelItem.freeEdgeId ||
        activeTtsModelId == BuiltinTtsModelItem.officialId) {
      return null;
    }
    for (final m in savedTtsModels) {
      if (m.enabled && (m.isActive || m.id == activeTtsModelId)) {
        return m;
      }
    }
    return null;
  }

  bool isBusyFor(String messageId) =>
      activeMessageId == messageId && (isSynthesizing || isPlaying);

  bool isPlayingMessage(String messageId) =>
      activeMessageId == messageId && isPlaying;

  bool isSynthesizingMessage(String messageId) =>
      activeMessageId == messageId && isSynthesizing;

  String get activeEngineDisplayName {
    final activeSaved = activeSavedTtsModel;
    if (activeSaved != null) {
      return '个人配音 · ${activeSaved.model}';
    }
    return switch (activeEngineProvider) {
      'gemini' => 'Gemini 3.8 情感演艺 TTS',
      'openai' => '云端情感 TTS（OpenAI 兼容）',
      'fish' => 'Fish Audio 二次元声优',
      _ => '内置微软神经语音（免费开箱）',
    };
  }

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
    String? resolvedVoiceId,
    bool? usedFallback,
    bool? autoSpeakReplies,
    VoiceReadMode? preferredReadMode,
    List<VoicePresetOption>? presets,
    String? activeEngineProvider,
    String? activeEngineModel,
    String? configSource,
    String? officialEngineProvider,
    UserTtsConfigSummary? userTtsConfig,
    List<SavedTtsModelItem>? savedTtsModels,
    List<BuiltinTtsModelItem>? builtinTtsModels,
    String? activeTtsModelId,
    List<TtsVoiceLibraryItem>? favoriteVoices,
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
      resolvedVoiceId: resolvedVoiceId ?? this.resolvedVoiceId,
      usedFallback: usedFallback ?? this.usedFallback,
      autoSpeakReplies: autoSpeakReplies ?? this.autoSpeakReplies,
      preferredReadMode: preferredReadMode ?? this.preferredReadMode,
      presets: presets ?? this.presets,
      activeEngineProvider: activeEngineProvider ?? this.activeEngineProvider,
      activeEngineModel: activeEngineModel ?? this.activeEngineModel,
      configSource: configSource ?? this.configSource,
      officialEngineProvider:
          officialEngineProvider ?? this.officialEngineProvider,
      userTtsConfig: userTtsConfig ?? this.userTtsConfig,
      savedTtsModels: savedTtsModels ?? this.savedTtsModels,
      builtinTtsModels: builtinTtsModels ?? this.builtinTtsModels,
      activeTtsModelId: activeTtsModelId ?? this.activeTtsModelId,
      favoriteVoices: favoriteVoices ?? this.favoriteVoices,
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

  void _applyServerStatusPayload(Map<String, dynamic> res) {
    if (_disposed) return;
    final rawPresets = res['presets'];
    final parsedPresets = rawPresets is List && rawPresets.isNotEmpty
        ? rawPresets
            .whereType<Map<String, dynamic>>()
            .map(VoicePresetOption.fromJson)
            .toList()
        : state.presets;
    final rawUserCfg = res['userConfig'] is Map<String, dynamic>
        ? res['userConfig'] as Map<String, dynamic>
        : null;
    final rawSaved = res['savedTtsModels'];
    final parsedSaved = rawSaved is List
        ? rawSaved
            .whereType<Map<String, dynamic>>()
            .map(SavedTtsModelItem.fromJson)
            .where((e) => e.id.isNotEmpty && e.model.isNotEmpty)
            .toList()
        : state.savedTtsModels;
    final rawBuiltins = res['builtinTtsModels'];
    final activeProvider =
        (res['activeProvider'] ?? state.activeEngineProvider).toString();
    final parsedBuiltins = rawBuiltins is List && rawBuiltins.isNotEmpty
        ? rawBuiltins
            .whereType<Map<String, dynamic>>()
            .map(BuiltinTtsModelItem.fromJson)
            .toList()
        : [
            BuiltinTtsModelItem.freeEdgeDefault.copyWith(
              isActive: activeProvider == 'edge',
            ),
          ];
    final rawFavs = res['favoriteVoices'];
    final parsedFavs = rawFavs is List
        ? rawFavs
            .whereType<Map<String, dynamic>>()
            .map(TtsVoiceLibraryItem.fromJson)
            .where((e) => e.voiceId.isNotEmpty)
            .toList()
        : state.favoriteVoices;
    state = state.copyWith(
      presets: parsedPresets,
      activeEngineProvider: activeProvider,
      activeEngineModel:
          (res['activeModel'] ?? state.activeEngineModel).toString(),
      configSource: (res['configSource'] ?? state.configSource).toString(),
      officialEngineProvider:
          (res['officialProvider'] ?? state.officialEngineProvider).toString(),
      userTtsConfig: rawUserCfg != null
          ? UserTtsConfigSummary.fromJson(rawUserCfg)
          : state.userTtsConfig,
      savedTtsModels: parsedSaved,
      builtinTtsModels: parsedBuiltins,
      activeTtsModelId:
          (res['activeTtsModelId'] ?? state.activeTtsModelId).toString().trim(),
      favoriteVoices: parsedFavs,
    );
  }

  static List<TtsModelQueryOption> suggestedModelsForProvider(String provider) {
    return switch (provider.trim().toLowerCase()) {
      'gemini' => const [
          TtsModelQueryOption(
            id: 'gemini-3.8-flash-preview-tts',
            label: 'Gemini 3.8 Flash 情感演艺配音（推荐）',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 'gemini-3.8-pro-preview-tts',
            label: 'Gemini 3.8 Pro 电影级配音',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 'gemini-2.5-flash-preview-tts',
            label: 'Gemini 2.5 Flash 情感配音',
            recommended: true,
          ),
        ],
      'fish' => const [
          TtsModelQueryOption(
            id: 'speech-1.6',
            label: 'Fish Audio Speech 1.6（二次元声优）',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 'speech-1.5',
            label: 'Fish Audio Speech 1.5',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 's1',
            label: 'Fish Audio S1 旗舰情感模型',
            recommended: true,
          ),
        ],
      _ => const [
          TtsModelQueryOption(
            id: 'gpt-4o-mini-tts',
            label: 'GPT-4o Mini TTS（情感指令演艺）',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 'tts-1-hd',
            label: 'OpenAI TTS-1 HD 高清人声',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 'tts-1',
            label: 'OpenAI TTS-1 极速流式',
            recommended: true,
          ),
          TtsModelQueryOption(
            id: 'FunAudioLLM/CosyVoice2-0.5B',
            label: 'SiliconFlow CosyVoice2 二次元人声',
            recommended: true,
          ),
        ],
    };
  }

  static String _maskKeyLocal(String raw) {
    final k = raw.trim();
    if (k.length >= 10) return '${k.substring(0, 4)}…${k.substring(k.length - 4)}';
    return k.isEmpty ? '' : '已配置';
  }

  void _reconcileLocalSavedTts(
    List<SavedTtsModelItem> nextList, {
    String? preferredActiveId,
  }) {
    final enabledList = nextList.where((m) => m.enabled).toList();
    final targetId = preferredActiveId ?? state.activeTtsModelId;

    if (targetId == BuiltinTtsModelItem.freeEdgeId ||
        targetId == BuiltinTtsModelItem.officialId) {
      final normalized =
          nextList.map((m) => m.copyWith(isActive: false)).toList();
      final nextBuiltins = state.builtinTtsModels
          .map((b) => b.copyWith(isActive: b.id == targetId))
          .toList();
      final isEdge = targetId == BuiltinTtsModelItem.freeEdgeId;
      state = state.copyWith(
        savedTtsModels: normalized,
        builtinTtsModels: nextBuiltins,
        activeTtsModelId: targetId,
        activeEngineProvider: isEdge ? 'edge' : state.officialEngineProvider,
        activeEngineModel: 'edge-neural',
        configSource: isEdge ? 'edge_free' : 'official',
        userTtsConfig: const UserTtsConfigSummary(),
      );
      return;
    }

    SavedTtsModelItem? active;
    for (final m in enabledList) {
      if (m.id == targetId) {
        active = m;
        break;
      }
    }
    active ??= enabledList.isNotEmpty ? enabledList.first : null;
    final normalized = nextList
        .map(
          (m) => m.copyWith(
            isActive: active != null && m.enabled && m.id == active.id,
          ),
        )
        .toList();
    final nextProvider = active?.provider ?? state.officialEngineProvider;
    final nextBuiltins = state.builtinTtsModels
        .map(
          (b) => b.copyWith(
            isActive: active == null &&
                ((b.target == 'edge' && nextProvider == 'edge') ||
                    (b.target == 'official' && nextProvider != 'edge')),
          ),
        )
        .toList();
    state = state.copyWith(
      savedTtsModels: normalized,
      builtinTtsModels: nextBuiltins,
      activeTtsModelId: active?.id ?? '',
      activeEngineProvider: nextProvider,
      activeEngineModel: active?.model ?? 'edge-neural',
      configSource: active != null ? 'user_custom' : 'edge_free',
      userTtsConfig: active != null
          ? UserTtsConfigSummary(
              enabled: true,
              provider: active.provider,
              baseUrl: active.baseUrl,
              model: active.model,
              defaultVoice: active.defaultVoice,
              fallbackToEdge: active.fallbackToEdge,
              hasApiKey: active.hasApiKey,
              apiKeyMasked: active.apiKeyMasked,
            )
          : const UserTtsConfigSummary(),
    );
  }

  /// 一键切回内置免费微软神经语音或站长官方全局配音引擎（完整保留玩家已保存的个人配音模型）
  Future<String?> useBuiltinTtsModel({String target = 'edge'}) async {
    final cleanTarget = target == 'official' ? 'official' : 'edge';
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/tts/user-models/use-builtin',
          {'target': cleanTarget},
        );
        _applyServerStatusPayload(res);
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '切换内置配音兜底失败：$e';
      }
    }

    _reconcileLocalSavedTts(
      state.savedTtsModels,
      preferredActiveId: cleanTarget == 'official'
          ? BuiltinTtsModelItem.officialId
          : BuiltinTtsModelItem.freeEdgeId,
    );
    return null;
  }

  /// 从服务器同步 10 套声线原型列表、当前有效 TTS 引擎状态与用户已保存的配音模型库
  Future<void> refreshEngineStatus() async {
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final res = await TavernApiClient.instance.getJson('/api/tts/presets');
      _applyServerStatusPayload(res);
    } catch (_) {}
  }

  /// 查询某个配音接口地址 + API Key 下可勾选保存的配音模型列表
  Future<
      ({
        List<TtsModelQueryOption> models,
        String? baseUrl,
        String? notice,
        String? error,
      })> queryUserTtsModels({
    required String provider,
    required String baseUrl,
    required String apiKey,
  }) async {
    final cleanProvider = provider.trim().toLowerCase();
    if (!TavernApiClient.instance.hasToken) {
      return (
        models: suggestedModelsForProvider(cleanProvider),
        baseUrl: baseUrl.trim(),
        notice: '当前为离线预览模式，已列出精选配音模型；登录正式账号后可实时拉取上游 Key 全量模型。',
        error: null,
      );
    }
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/tts/user-models/query',
        {
          'provider': cleanProvider,
          'baseUrl': baseUrl.trim(),
          'apiKey': apiKey.trim(),
        },
        timeout: const Duration(seconds: 25),
      );
      final raw = res['models'];
      final list = raw is List
          ? raw
              .whereType<Map<String, dynamic>>()
              .map(TtsModelQueryOption.fromJson)
              .where((m) => m.id.isNotEmpty)
              .toList()
          : const <TtsModelQueryOption>[];
      return (
        models: list,
        baseUrl: res['baseUrl']?.toString(),
        notice: res['notice']?.toString(),
        error: null,
      );
    } on ApiException catch (e) {
      return (
        models: const <TtsModelQueryOption>[],
        baseUrl: null,
        notice: null,
        error: e.message,
      );
    } catch (e) {
      return (
        models: const <TtsModelQueryOption>[],
        baseUrl: null,
        notice: null,
        error: '查询配音模型失败：$e',
      );
    }
  }

  /// 批量勾选保存 1~N 个喜欢的配音大模型（默认全部启用）
  Future<({int addedCount, int updatedCount, String? error})>
      batchSaveUserTtsModels({
    required String provider,
    required String baseUrl,
    required String apiKey,
    String defaultVoice = '',
    bool fallbackToEdge = true,
    required List<TtsModelQueryOption> models,
    bool activateFirst = true,
  }) async {
    if (models.isEmpty) {
      return (addedCount: 0, updatedCount: 0, error: '请先勾选至少 1 个配音模型');
    }
    final cleanProvider = provider.trim().toLowerCase();
    final cleanUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanKey = apiKey.trim();

    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/tts/user-models/batch',
          {
            'provider': cleanProvider,
            'baseUrl': cleanUrl,
            'apiKey': cleanKey,
            'defaultVoice': defaultVoice.trim(),
            'fallbackToEdge': fallbackToEdge,
            'models': models
                .map(
                  (m) => {
                    'id': m.id.trim(),
                    'label': m.displayLabel,
                    'defaultVoice': m.defaultVoice.isNotEmpty
                        ? m.defaultVoice
                        : defaultVoice.trim(),
                  },
                )
                .toList(),
            'activateFirst': activateFirst,
          },
        );
        _applyServerStatusPayload(res);
        return (
          addedCount: (res['addedCount'] as num?)?.toInt() ?? 0,
          updatedCount: (res['updatedCount'] as num?)?.toInt() ?? 0,
          error: null,
        );
      } on ApiException catch (e) {
        return (addedCount: 0, updatedCount: 0, error: e.message);
      } catch (e) {
        return (addedCount: 0, updatedCount: 0, error: '保存配音模型失败：$e');
      }
    }

    // 游客/离线预览本地状态写入
    final nextList = [...state.savedTtsModels];
    var added = 0;
    var updated = 0;
    String? firstId;
    for (var i = 0; i < models.length; i++) {
      final m = models[i];
      final mid = m.id.trim();
      if (mid.isEmpty) continue;
      final existIdx = nextList.indexWhere(
        (x) =>
            x.provider == cleanProvider &&
            x.baseUrl.toLowerCase() == cleanUrl.toLowerCase() &&
            x.model == mid,
      );
      final resolvedVoice = m.defaultVoice.isNotEmpty
          ? m.defaultVoice
          : defaultVoice.trim();
      if (existIdx >= 0) {
        final old = nextList[existIdx];
        final merged = old.copyWith(
          label: m.displayLabel,
          defaultVoice:
              resolvedVoice.isNotEmpty ? resolvedVoice : old.defaultVoice,
          fallbackToEdge: fallbackToEdge,
          hasApiKey: cleanKey.isNotEmpty || old.hasApiKey,
          apiKeyMasked: cleanKey.isNotEmpty
              ? _maskKeyLocal(cleanKey)
              : old.apiKeyMasked,
          enabled: true,
        );
        nextList[existIdx] = merged;
        firstId ??= merged.id;
        updated++;
      } else {
        final newId = 'ut_local_${DateTime.now().microsecondsSinceEpoch}_$i';
        nextList.add(
          SavedTtsModelItem(
            id: newId,
            label: m.displayLabel,
            provider: cleanProvider,
            baseUrl: cleanUrl,
            model: mid,
            defaultVoice: resolvedVoice,
            fallbackToEdge: fallbackToEdge,
            hasApiKey: cleanKey.isNotEmpty,
            apiKeyMasked: _maskKeyLocal(cleanKey),
            enabled: true,
          ),
        );
        firstId ??= newId;
        added++;
      }
    }
    _reconcileLocalSavedTts(
      nextList,
      preferredActiveId: activateFirst ? firstId : null,
    );
    return (addedCount: added, updatedCount: updated, error: null);
  }

  /// 更新单条已保存的配音模型（单独启用/关闭、一键激活或修改默认音色）
  Future<String?> updateSavedTtsModel(
    String itemId, {
    bool? enabled,
    bool? activate,
    String? label,
    String? defaultVoice,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.patchJson(
          '/api/tts/user-models/$itemId',
          {
            if (enabled != null) 'enabled': enabled,
            if (activate != null) 'activate': activate,
            if (label != null) 'label': label.trim(),
            if (defaultVoice != null) 'defaultVoice': defaultVoice.trim(),
          },
        );
        _applyServerStatusPayload(res);
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '更新配音模型失败：$e';
      }
    }

    final idx = state.savedTtsModels.indexWhere((x) => x.id == itemId);
    if (idx < 0) return '未找到对应的已保存配音模型';
    final nextList = [...state.savedTtsModels];
    var target = nextList[idx];
    if (label != null && label.trim().isNotEmpty) {
      target = target.copyWith(label: label.trim());
    }
    if (defaultVoice != null) {
      target = target.copyWith(defaultVoice: defaultVoice.trim());
    }
    if (enabled != null) {
      target = target.copyWith(enabled: enabled);
    }
    if (activate == true) {
      target = target.copyWith(enabled: true);
    }
    nextList[idx] = target;
    _reconcileLocalSavedTts(
      nextList,
      preferredActiveId: activate == true
          ? itemId
          : (enabled == false && state.activeTtsModelId == itemId
              ? ''
              : state.activeTtsModelId),
    );
    return null;
  }

  /// 删除单条已保存的配音模型
  Future<String?> deleteSavedTtsModel(String itemId) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance
            .deleteJson('/api/tts/user-models/$itemId');
        _applyServerStatusPayload(res);
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '删除配音模型失败：$e';
      }
    }

    final nextList =
        state.savedTtsModels.where((x) => x.id != itemId).toList();
    _reconcileLocalSavedTts(
      nextList,
      preferredActiveId:
          state.activeTtsModelId == itemId ? '' : state.activeTtsModelId,
    );
    return null;
  }

  /// 保存用户个人私有 TTS 渠道配置（保留向后兼容）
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
      _applyServerStatusPayload(res);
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

  /// 查询指定或当前生效 TTS 引擎的音源库（融合个人收藏 + 实时上游音色 + 官方预置音色）
  Future<
      ({
        List<TtsVoiceLibraryItem> voices,
        String provider,
        String model,
        String notice,
        String? error,
      })> queryVoiceCatalog({
    String? provider,
    String baseUrl = '',
    String apiKey = '',
    String model = '',
    String? savedModelId,
    String search = '',
    bool includeUpstream = true,
    bool onlyMine = false,
  }) async {
    final effProvider = (provider != null && provider.trim().isNotEmpty)
        ? provider.trim().toLowerCase()
        : state.activeEngineProvider;
    final effModel = model.trim().isNotEmpty
        ? model.trim()
        : (effProvider == state.activeEngineProvider
            ? state.activeEngineModel
            : '');
    final effBaseUrl = baseUrl.trim().isNotEmpty
        ? baseUrl.trim()
        : (effProvider == state.activeEngineProvider
            ? (state.activeSavedTtsModel?.baseUrl ?? state.userTtsConfig.baseUrl)
            : '');

    if (!TavernApiClient.instance.hasToken) {
      final local = TtsVoiceLibraryItem.localCatalogFor(
        effProvider,
        model: effModel,
        baseUrl: effBaseUrl,
        favorites: state.favoriteVoices,
      );
      final q = search.trim().toLowerCase();
      final filtered = q.isEmpty
          ? local
          : local
              .where(
                (v) =>
                    v.voiceId.toLowerCase().contains(q) ||
                    v.name.toLowerCase().contains(q) ||
                    v.description.toLowerCase().contains(q) ||
                    v.tags.any((t) => t.toLowerCase().contains(q)),
              )
              .toList();
      return (
        voices: filtered,
        provider: effProvider,
        model: effModel,
        notice: effProvider == 'fish'
            ? '登录后填入 Fish Audio Key 可实时搜索社区与个人音源库，当前也可直接在下方收藏 Reference ID。'
            : '',
        error: null,
      );
    }

    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/tts/voices/catalog',
        {
          if (provider != null && provider.trim().isNotEmpty)
            'provider': provider.trim().toLowerCase(),
          'baseUrl': baseUrl.trim(),
          'apiKey': apiKey.trim(),
          'model': model.trim(),
          if (savedModelId != null && savedModelId.trim().isNotEmpty)
            'savedModelId': savedModelId.trim(),
          'search': search.trim(),
          'includeUpstream': includeUpstream,
          'onlyMine': onlyMine,
        },
        timeout: const Duration(seconds: 18),
      );
      final rawVoices = res['voices'];
      final voices = rawVoices is List
          ? rawVoices
              .whereType<Map<String, dynamic>>()
              .map(TtsVoiceLibraryItem.fromJson)
              .where((v) => v.voiceId.isNotEmpty)
              .toList()
          : const <TtsVoiceLibraryItem>[];
      final rawFavs = res['favoriteVoices'];
      if (rawFavs is List && !_disposed) {
        final favs = rawFavs
            .whereType<Map<String, dynamic>>()
            .map(TtsVoiceLibraryItem.fromJson)
            .where((v) => v.voiceId.isNotEmpty)
            .toList();
        state = state.copyWith(favoriteVoices: favs);
      }
      return (
        voices: voices,
        provider: (res['provider'] ?? effProvider).toString(),
        model: (res['model'] ?? effModel).toString(),
        notice: (res['notice'] ?? '').toString(),
        error: null,
      );
    } on ApiException catch (e) {
      return (
        voices: TtsVoiceLibraryItem.localCatalogFor(
          effProvider,
          model: effModel,
          baseUrl: effBaseUrl,
          favorites: state.favoriteVoices,
        ),
        provider: effProvider,
        model: effModel,
        notice: '',
        error: e.message,
      );
    } catch (e) {
      return (
        voices: TtsVoiceLibraryItem.localCatalogFor(
          effProvider,
          model: effModel,
          baseUrl: effBaseUrl,
          favorites: state.favoriteVoices,
        ),
        provider: effProvider,
        model: effModel,
        notice: '',
        error: '拉取上游音源库失败，已显示内置音源库：$e',
      );
    }
  }

  /// 收藏常用音色至账号个人收藏夹（离线模式自动本地持久化至当前会话）
  Future<String?> saveFavoriteVoice(TtsVoiceLibraryItem item) async {
    if (item.voiceId.trim().isEmpty) return '音色 ID 不能为空';
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/tts/favorite-voices',
          item.toSaveFavoriteJson(),
        );
        _applyServerStatusPayload(res);
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '收藏音色失败：$e';
      }
    }

    final existingIdx = state.favoriteVoices.indexWhere(
      (x) => x.provider == item.provider && x.voiceId == item.voiceId,
    );
    final nextFavs = [...state.favoriteVoices];
    final normalized = item.copyWith(
      source: 'favorite',
      isFavorite: true,
      favoriteId: item.favoriteId.isNotEmpty
          ? item.favoriteId
          : 'fv_local_${DateTime.now().microsecondsSinceEpoch}',
    );
    if (existingIdx >= 0) {
      nextFavs[existingIdx] = normalized;
    } else {
      nextFavs.insert(0, normalized);
    }
    state = state.copyWith(favoriteVoices: nextFavs);
    return null;
  }

  /// 取消收藏某条个人常用音色
  Future<String?> deleteFavoriteVoice(String favIdOrVoiceId) async {
    final clean = favIdOrVoiceId.trim();
    if (clean.isEmpty) return null;
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.deleteJson(
          '/api/tts/favorite-voices/${Uri.encodeComponent(clean)}',
        );
        _applyServerStatusPayload(res);
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '取消收藏失败：$e';
      }
    }

    final nextFavs = state.favoriteVoices
        .where((x) => x.favoriteId != clean && x.voiceId != clean)
        .toList();
    state = state.copyWith(favoriteVoices: nextFavs);
    return null;
  }

  /// 试听指定声线原型、音源库音色或角色当前演戏风格
  Future<String?> auditionVoice({
    required CharacterVoiceConfig voiceConfig,
    String? sampleText,
    String? savedModelId,
    String? provider,
    String? baseUrl,
    String? apiKey,
    String? model,
  }) async {
    final presetId = voiceConfig.voicePresetId.trim().isEmpty
        ? 'sakura_genki'
        : voiceConfig.voicePresetId.trim();
    final voiceKey = voiceConfig.customVoiceId.trim().isNotEmpty
        ? voiceConfig.customVoiceId.trim()
        : presetId;
    final msgId = '__audition_$voiceKey';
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
      voiceLabel: voiceConfig.customVoiceId.trim().isNotEmpty
          ? voiceConfig.customVoiceId.trim()
          : VoicePresetOption.byId(presetId).label,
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
          if (savedModelId != null && savedModelId.trim().isNotEmpty)
            'savedModelId': savedModelId.trim(),
          if (provider != null && provider.trim().isNotEmpty)
            'provider': provider.trim().toLowerCase(),
          if (baseUrl != null && baseUrl.trim().isNotEmpty)
            'baseUrl': baseUrl.trim(),
          if (apiKey != null && apiKey.trim().isNotEmpty)
            'apiKey': apiKey.trim(),
          if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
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
      final travelerName =
          (ref.read(authControllerProvider).user?.nickname ?? '').trim();
      final res = await TavernApiClient.instance.postJson(
        '/api/tts/synthesize',
        {
          'text': rawText,
          'characterId': character.id,
          'characterName': character.name,
          'characterPersona': character.systemPersona,
          if (travelerName.isNotEmpty) 'travelerName': travelerName,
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
    final resolvedVoiceId = (res['resolvedVoiceId'] ?? '').toString().trim();
    final usedFallback = res['usedFallback'] == true || notice.isNotEmpty;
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
      resolvedVoiceId: resolvedVoiceId,
      usedFallback: usedFallback,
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
