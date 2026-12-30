import 'package:flutter/material.dart';

/// 阿卡狄亚 8 档物品品质对应配色（完美还原终端暗夜玫瑰金视觉）
Color arcadiaQualityColor(String quality) {
  switch (quality.trim()) {
    case '精良':
      return const Color(0xFF34D399);
    case '非凡':
      return const Color(0xFF38BDF8);
    case '稀有':
      return const Color(0xFF60A5FA);
    case '史诗':
      return const Color(0xFFC084FC);
    case '传说':
      return const Color(0xFFF59E0B);
    case '神话':
      return const Color(0xFFFB7185);
    case '禁忌':
      return const Color(0xFFE879F9);
    default:
      return const Color(0xFF94A3B8);
  }
}

Color arcadiaRankColor(String rank) {
  switch (rank.trim().toUpperCase()) {
    case 'SSS':
    case 'SS':
      return const Color(0xFFFB7185);
    case 'S':
      return const Color(0xFFF59E0B);
    case 'A':
      return const Color(0xFFC084FC);
    case 'B':
      return const Color(0xFF60A5FA);
    case 'C':
      return const Color(0xFF34D399);
    default:
      return const Color(0xFF94A3B8);
  }
}

Color arcadiaEffectKindColor(String kind) {
  switch (kind.trim()) {
    case '增益':
    case '祝福':
      return const Color(0xFF34D399);
    case '减益':
    case '诅咒':
      return const Color(0xFFFB7185);
    case '契约':
      return const Color(0xFFC084FC);
    case '环境':
      return const Color(0xFF38BDF8);
    default:
      return const Color(0xFFF472B6);
  }
}

const List<String> kArcadiaQualities = <String>[
  '普通',
  '精良',
  '非凡',
  '稀有',
  '史诗',
  '传说',
  '神话',
  '禁忌',
];

const List<String> kArcadiaQuestRanks = <String>[
  'E',
  'D',
  'C',
  'B',
  'A',
  'S',
  'SS',
  'SSS',
];

const List<String> kArcadiaSkillCategories = <String>[
  '体术',
  '社交',
  '经营',
  '知识',
  '魔法',
  '生活',
  '特殊',
];

const List<String> kArcadiaSkillLevels = <String>[
  '入门',
  '熟练',
  '精通',
  '大师',
  '宗师',
];

const List<String> kArcadiaEffectKinds = <String>[
  '增益',
  '减益',
  '状态',
  '契约',
  '诅咒',
  '环境',
];

const List<String> kArcadiaTattooKinds = <String>[
  '普通纹身',
  '魔法纹身',
  '契约印记',
  '诅咒印记',
  '祝福印记',
  '其他印记',
];

const List<String> kArcadiaModKinds = <String>[
  '身体改造',
  '机械改造',
  '生物改造',
  '魔法改造',
  '精神改造',
  '其他改造',
];

@immutable
class ArcadiaAnnouncement {
  const ArcadiaAnnouncement({
    this.version = '2.24.0',
    this.title = '版本更新',
    this.body = '',
  });

  final String version;
  final String title;
  final String body;

  factory ArcadiaAnnouncement.fromJson(Map<String, dynamic> j) =>
      ArcadiaAnnouncement(
        version: (j['version'] ?? '2.24.0').toString(),
        title: (j['title'] ?? '版本更新').toString(),
        body: (j['body'] ?? '').toString(),
      );
}

@immutable
class ArcadiaUpstreamInfo {
  const ArcadiaUpstreamInfo({
    this.repo = 'QingyuanSTUDIO/ArcadiaItemWorkshop-v2',
    this.repoUrl = 'https://github.com/QingyuanSTUDIO/ArcadiaItemWorkshop-v2',
    this.version = '2.24.0',
    this.lastSyncAt = '',
    this.source = 'builtin_baseline',
    this.syncError = '',
    this.typesByCategory = const <String, List<String>>{},
    this.tagGroups = const <String, List<String>>{},
    this.announcement = const ArcadiaAnnouncement(),
  });

  final String repo;
  final String repoUrl;
  final String version;
  final String lastSyncAt;
  final String source;
  final String syncError;
  final Map<String, List<String>> typesByCategory;
  final Map<String, List<String>> tagGroups;
  final ArcadiaAnnouncement announcement;

  List<String> get categories => typesByCategory.keys.toList();

  ArcadiaUpstreamInfo copyWith({
    String? version,
    String? lastSyncAt,
    String? source,
    String? syncError,
    ArcadiaAnnouncement? announcement,
  }) =>
      ArcadiaUpstreamInfo(
        repo: repo,
        repoUrl: repoUrl,
        version: version ?? this.version,
        lastSyncAt: lastSyncAt ?? this.lastSyncAt,
        source: source ?? this.source,
        syncError: syncError ?? this.syncError,
        typesByCategory: typesByCategory,
        tagGroups: tagGroups,
        announcement: announcement ?? this.announcement,
      );

  factory ArcadiaUpstreamInfo.fromJson(Map<String, dynamic> j) {
    final vocab = j['vocabulary'] is Map
        ? Map<String, dynamic>.from(j['vocabulary'] as Map)
        : const <String, dynamic>{};
    final rawTypes = vocab['types'] is Map
        ? Map<String, dynamic>.from(vocab['types'] as Map)
        : const <String, dynamic>{};
    final rawTags = vocab['tagGroups'] is Map
        ? Map<String, dynamic>.from(vocab['tagGroups'] as Map)
        : const <String, dynamic>{};
    final types = <String, List<String>>{};
    for (final e in rawTypes.entries) {
      if (e.value is List) {
        types[e.key] = (e.value as List).map((x) => x.toString()).toList();
      }
    }
    final tags = <String, List<String>>{};
    for (final e in rawTags.entries) {
      if (e.value is List) {
        tags[e.key] = (e.value as List).map((x) => x.toString()).toList();
      }
    }
    final ann = j['announcement'] is Map
        ? ArcadiaAnnouncement.fromJson(
            Map<String, dynamic>.from(j['announcement'] as Map),
          )
        : const ArcadiaAnnouncement();
    return ArcadiaUpstreamInfo(
      repo: (j['repo'] ?? 'QingyuanSTUDIO/ArcadiaItemWorkshop-v2').toString(),
      repoUrl: (j['repoUrl'] ??
              'https://github.com/QingyuanSTUDIO/ArcadiaItemWorkshop-v2')
          .toString(),
      version: (j['version'] ?? '2.24.0').toString(),
      lastSyncAt: (j['lastSyncAt'] ?? '').toString(),
      source: (j['source'] ?? 'builtin_baseline').toString(),
      syncError: (j['syncError'] ?? '').toString(),
      typesByCategory: types,
      tagGroups: tags,
      announcement: ann,
    );
  }
}

@immutable
class ArcadiaTitleItem {
  const ArcadiaTitleItem({
    required this.id,
    required this.name,
    this.desc = '',
    this.unlocked = false,
  });

  final String id;
  final String name;
  final String desc;
  final bool unlocked;

  factory ArcadiaTitleItem.fromJson(Map<String, dynamic> j) => ArcadiaTitleItem(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        desc: (j['desc'] ?? '').toString(),
        unlocked: j['unlocked'] == true,
      );
}

@immutable
class ArcadiaCreatorProfile {
  const ArcadiaCreatorProfile({
    this.userId = '',
    this.nickname = '旅人',
    this.shortCode = '#100001',
    this.points = 1000,
    this.activeTitleId = 'traveler',
    this.activeTitleName = '万界旅者',
    this.titles = const <ArcadiaTitleItem>[],
    this.worksCount = 0,
    this.likesReceived = 0,
    this.downloadsReceived = 0,
    this.collectedCount = 0,
    this.chatMessagesCount = 0,
    this.questTotal = 0,
    this.questByRank = const <String, int>{},
    this.externalServerUrl = '',
    this.hasExternalToken = false,
    this.externalUsername = '',
    this.externalConnected = false,
    this.externalPoints = 0,
    this.externalShortCode = '',
    this.externalTitleName = '',
  });

  final String userId;
  final String nickname;
  final String shortCode;
  final int points;
  final String activeTitleId;
  final String activeTitleName;
  final List<ArcadiaTitleItem> titles;
  final int worksCount;
  final int likesReceived;
  final int downloadsReceived;
  final int collectedCount;
  final int chatMessagesCount;
  final int questTotal;
  final Map<String, int> questByRank;
  final String externalServerUrl;
  final bool hasExternalToken;
  final String externalUsername;
  final bool externalConnected;
  final int externalPoints;
  final String externalShortCode;
  final String externalTitleName;

  ArcadiaCreatorProfile copyWith({
    int? points,
    String? activeTitleId,
    String? activeTitleName,
    List<ArcadiaTitleItem>? titles,
    int? worksCount,
    int? likesReceived,
    int? downloadsReceived,
    int? collectedCount,
    int? chatMessagesCount,
    int? questTotal,
    Map<String, int>? questByRank,
    String? externalServerUrl,
    bool? hasExternalToken,
    String? externalUsername,
    bool? externalConnected,
    int? externalPoints,
    String? externalShortCode,
    String? externalTitleName,
  }) =>
      ArcadiaCreatorProfile(
        userId: userId,
        nickname: nickname,
        shortCode: shortCode,
        points: points ?? this.points,
        activeTitleId: activeTitleId ?? this.activeTitleId,
        activeTitleName: activeTitleName ?? this.activeTitleName,
        titles: titles ?? this.titles,
        worksCount: worksCount ?? this.worksCount,
        likesReceived: likesReceived ?? this.likesReceived,
        downloadsReceived: downloadsReceived ?? this.downloadsReceived,
        collectedCount: collectedCount ?? this.collectedCount,
        chatMessagesCount: chatMessagesCount ?? this.chatMessagesCount,
        questTotal: questTotal ?? this.questTotal,
        questByRank: questByRank ?? this.questByRank,
        externalServerUrl: externalServerUrl ?? this.externalServerUrl,
        hasExternalToken: hasExternalToken ?? this.hasExternalToken,
        externalUsername: externalUsername ?? this.externalUsername,
        externalConnected: externalConnected ?? this.externalConnected,
        externalPoints: externalPoints ?? this.externalPoints,
        externalShortCode: externalShortCode ?? this.externalShortCode,
        externalTitleName: externalTitleName ?? this.externalTitleName,
      );

  factory ArcadiaCreatorProfile.fromJson(Map<String, dynamic> j) {
    final rawTitles = j['titles'] as List<dynamic>? ?? const [];
    final qstats = j['questStats'] is Map
        ? Map<String, dynamic>.from(j['questStats'] as Map)
        : const <String, dynamic>{};
    final rawRanks = qstats['byRank'] is Map
        ? Map<String, dynamic>.from(qstats['byRank'] as Map)
        : const <String, dynamic>{};
    final extUrl = (j['externalServerUrl'] ?? '').toString();
    final hasTok = j['hasExternalToken'] == true;
    return ArcadiaCreatorProfile(
      userId: (j['userId'] ?? '').toString(),
      nickname: (j['nickname'] ?? '旅人').toString(),
      shortCode: (j['shortCode'] ?? '#100001').toString(),
      points: (j['points'] as num?)?.toInt() ?? 1000,
      activeTitleId: (j['activeTitleId'] ?? 'traveler').toString(),
      activeTitleName: (j['activeTitleName'] ?? '万界旅者').toString(),
      titles: rawTitles
          .whereType<Map>()
          .map((e) => ArcadiaTitleItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      worksCount: (j['worksCount'] as num?)?.toInt() ?? 0,
      likesReceived: (j['likesReceived'] as num?)?.toInt() ?? 0,
      downloadsReceived: (j['downloadsReceived'] as num?)?.toInt() ?? 0,
      collectedCount: (j['collectedCount'] as num?)?.toInt() ?? 0,
      chatMessagesCount: (j['chatMessagesCount'] as num?)?.toInt() ?? 0,
      questTotal: (qstats['total'] as num?)?.toInt() ?? 0,
      questByRank: rawRanks.map((k, v) => MapEntry(k, (v as num?)?.toInt() ?? 0)),
      externalServerUrl: extUrl,
      hasExternalToken: hasTok,
      externalUsername: (j['externalUsername'] ?? '').toString(),
      externalConnected: j['externalConnected'] == true || (extUrl.isNotEmpty && hasTok),
      externalPoints: (j['externalPoints'] as num?)?.toInt() ?? 0,
      externalShortCode: (j['externalShortCode'] ?? '').toString(),
      externalTitleName: (j['externalTitleName'] ?? '').toString(),
    );
  }
}

@immutable
class ArcadiaItemRecord {
  const ArcadiaItemRecord({
    required this.id,
    required this.name,
    this.category = '道具',
    this.itemType = '特殊道具',
    this.quality = '普通',
    this.quantity = 1,
    this.unit = '件',
    this.value = 0,
    this.state = '完美',
    this.durability = 100,
    this.maxDurability = 100,
    this.slot = '',
    this.description = '',
    this.effects = const <String>[],
    this.origin = '',
    this.locked = false,
    this.equipped = false,
  });

  final String id;
  final String name;
  final String category;
  final String itemType;
  final String quality;
  final int quantity;
  final String unit;
  final int value;
  final String state;
  final int durability;
  final int maxDurability;
  final String slot;
  final String description;
  final List<String> effects;
  final String origin;
  final bool locked;
  final bool equipped;

  ArcadiaItemRecord copyWith({
    String? name,
    String? category,
    String? itemType,
    String? quality,
    int? quantity,
    String? unit,
    int? value,
    String? state,
    int? durability,
    int? maxDurability,
    String? slot,
    String? description,
    List<String>? effects,
    String? origin,
    bool? locked,
    bool? equipped,
  }) =>
      ArcadiaItemRecord(
        id: id,
        name: name ?? this.name,
        category: category ?? this.category,
        itemType: itemType ?? this.itemType,
        quality: quality ?? this.quality,
        quantity: quantity ?? this.quantity,
        unit: unit ?? this.unit,
        value: value ?? this.value,
        state: state ?? this.state,
        durability: durability ?? this.durability,
        maxDurability: maxDurability ?? this.maxDurability,
        slot: slot ?? this.slot,
        description: description ?? this.description,
        effects: effects ?? this.effects,
        origin: origin ?? this.origin,
        locked: locked ?? this.locked,
        equipped: equipped ?? this.equipped,
      );

  factory ArcadiaItemRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaItemRecord(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        category: (j['category'] ?? '道具').toString(),
        itemType: (j['itemType'] ?? '特殊道具').toString(),
        quality: (j['quality'] ?? '普通').toString(),
        quantity: (j['quantity'] as num?)?.toInt() ?? 1,
        unit: (j['unit'] ?? '件').toString(),
        value: (j['value'] as num?)?.toInt() ?? 0,
        state: (j['state'] ?? '完美').toString(),
        durability: (j['durability'] as num?)?.toInt() ?? 100,
        maxDurability: (j['maxDurability'] as num?)?.toInt() ?? 100,
        slot: (j['slot'] ?? '').toString(),
        description: (j['description'] ?? '').toString(),
        effects: (j['effects'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.trim().isNotEmpty)
            .toList(),
        origin: (j['origin'] ?? '').toString(),
        locked: j['locked'] == true,
        equipped: j['equipped'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'category': category,
        'itemType': itemType,
        'quality': quality,
        'quantity': quantity,
        'unit': unit,
        'value': value,
        'state': state,
        'durability': durability,
        'maxDurability': maxDurability,
        'slot': slot,
        'description': description,
        'effects': effects,
        'origin': origin,
        'locked': locked,
        'equipped': equipped,
      };
}

// ─────────────── 人物 7 大模块结构化数据（概览/技能/效果/身体/关系/纹身/改造） ───────────────

@immutable
class ArcadiaCharacterAttribute {
  const ArcadiaCharacterAttribute({
    required this.id,
    required this.name,
    this.value = 0,
    this.maxValue = 100,
    this.unit = '',
    this.note = '',
    this.locked = false,
  });

  final String id;
  final String name;
  final int value;
  final int maxValue;
  final String unit;
  final String note;
  final bool locked;

  ArcadiaCharacterAttribute copyWith({
    String? name,
    int? value,
    int? maxValue,
    String? unit,
    String? note,
    bool? locked,
  }) =>
      ArcadiaCharacterAttribute(
        id: id,
        name: name ?? this.name,
        value: value ?? this.value,
        maxValue: maxValue ?? this.maxValue,
        unit: unit ?? this.unit,
        note: note ?? this.note,
        locked: locked ?? this.locked,
      );

  factory ArcadiaCharacterAttribute.fromJson(Map<String, dynamic> j) =>
      ArcadiaCharacterAttribute(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        value: (j['value'] as num?)?.toInt() ?? 0,
        maxValue: ((j['maxValue'] as num?)?.toInt() ?? 100).clamp(1, 999999),
        unit: (j['unit'] ?? '').toString(),
        note: (j['note'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'value': value,
        'maxValue': maxValue,
        'unit': unit,
        'note': note,
        'locked': locked,
      };
}

@immutable
class ArcadiaCharacterOverview {
  const ArcadiaCharacterOverview({
    this.age = '',
    this.gender = '',
    this.race = '',
    this.occupation = '',
    this.attributes = const <ArcadiaCharacterAttribute>[],
  });

  final String age;
  final String gender;
  final String race;
  final String occupation;
  final List<ArcadiaCharacterAttribute> attributes;

  ArcadiaCharacterOverview copyWith({
    String? age,
    String? gender,
    String? race,
    String? occupation,
    List<ArcadiaCharacterAttribute>? attributes,
  }) =>
      ArcadiaCharacterOverview(
        age: age ?? this.age,
        gender: gender ?? this.gender,
        race: race ?? this.race,
        occupation: occupation ?? this.occupation,
        attributes: attributes ?? this.attributes,
      );

  factory ArcadiaCharacterOverview.fromJson(Map<String, dynamic> j) =>
      ArcadiaCharacterOverview(
        age: (j['age'] ?? '').toString(),
        gender: (j['gender'] ?? '').toString(),
        race: (j['race'] ?? '').toString(),
        occupation: (j['occupation'] ?? '').toString(),
        attributes: (j['attributes'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) =>
                ArcadiaCharacterAttribute.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'age': age,
        'gender': gender,
        'race': race,
        'occupation': occupation,
        'attributes': attributes.map((e) => e.toJson()).toList(),
      };
}

@immutable
class ArcadiaSkillRecord {
  const ArcadiaSkillRecord({
    required this.id,
    required this.name,
    this.category = '特殊',
    this.level = '入门',
    this.progress = 30,
    this.description = '',
    this.locked = false,
  });

  final String id;
  final String name;
  final String category;
  final String level;
  final int progress;
  final String description;
  final bool locked;

  ArcadiaSkillRecord copyWith({
    String? name,
    String? category,
    String? level,
    int? progress,
    String? description,
    bool? locked,
  }) =>
      ArcadiaSkillRecord(
        id: id,
        name: name ?? this.name,
        category: category ?? this.category,
        level: level ?? this.level,
        progress: progress ?? this.progress,
        description: description ?? this.description,
        locked: locked ?? this.locked,
      );

  factory ArcadiaSkillRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaSkillRecord(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        category: (j['category'] ?? '特殊').toString(),
        level: (j['level'] ?? '入门').toString(),
        progress: ((j['progress'] as num?)?.toInt() ?? 30).clamp(0, 100),
        description: (j['description'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'category': category,
        'level': level,
        'progress': progress,
        'description': description,
        'locked': locked,
      };
}

@immutable
class ArcadiaEffectRecord {
  const ArcadiaEffectRecord({
    required this.id,
    required this.name,
    this.kind = '状态',
    this.intensity = '',
    this.duration = '持续',
    this.source = '',
    this.description = '',
    this.locked = false,
  });

  final String id;
  final String name;
  final String kind;
  final String intensity;
  final String duration;
  final String source;
  final String description;
  final bool locked;

  ArcadiaEffectRecord copyWith({
    String? name,
    String? kind,
    String? intensity,
    String? duration,
    String? source,
    String? description,
    bool? locked,
  }) =>
      ArcadiaEffectRecord(
        id: id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        intensity: intensity ?? this.intensity,
        duration: duration ?? this.duration,
        source: source ?? this.source,
        description: description ?? this.description,
        locked: locked ?? this.locked,
      );

  factory ArcadiaEffectRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaEffectRecord(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        kind: (j['kind'] ?? '状态').toString(),
        intensity: (j['intensity'] ?? '').toString(),
        duration: (j['duration'] ?? '持续').toString(),
        source: (j['source'] ?? '').toString(),
        description: (j['description'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'kind': kind,
        'intensity': intensity,
        'duration': duration,
        'source': source,
        'description': description,
        'locked': locked,
      };
}

@immutable
class ArcadiaBodyPart {
  const ArcadiaBodyPart({
    required this.id,
    required this.part,
    this.state = '正常',
    this.description = '',
    this.locked = false,
  });

  final String id;
  final String part;
  final String state;
  final String description;
  final bool locked;

  ArcadiaBodyPart copyWith({
    String? part,
    String? state,
    String? description,
    bool? locked,
  }) =>
      ArcadiaBodyPart(
        id: id,
        part: part ?? this.part,
        state: state ?? this.state,
        description: description ?? this.description,
        locked: locked ?? this.locked,
      );

  factory ArcadiaBodyPart.fromJson(Map<String, dynamic> j) => ArcadiaBodyPart(
        id: (j['id'] ?? '').toString(),
        part: (j['part'] ?? '').toString(),
        state: (j['state'] ?? '正常').toString(),
        description: (j['description'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'part': part,
        'state': state,
        'description': description,
        'locked': locked,
      };
}

@immutable
class ArcadiaBodyState {
  const ArcadiaBodyState({
    this.summary = '',
    this.height = '',
    this.build = '',
    this.skin = '',
    this.hair = '',
    this.eyes = '',
    this.clothing = '',
    this.condition = '',
    this.sensitivity = '',
    this.parts = const <ArcadiaBodyPart>[],
  });

  final String summary;
  final String height;
  final String build;
  final String skin;
  final String hair;
  final String eyes;
  final String clothing;
  final String condition;
  final String sensitivity;
  final List<ArcadiaBodyPart> parts;

  ArcadiaBodyState copyWith({
    String? summary,
    String? height,
    String? build,
    String? skin,
    String? hair,
    String? eyes,
    String? clothing,
    String? condition,
    String? sensitivity,
    List<ArcadiaBodyPart>? parts,
  }) =>
      ArcadiaBodyState(
        summary: summary ?? this.summary,
        height: height ?? this.height,
        build: build ?? this.build,
        skin: skin ?? this.skin,
        hair: hair ?? this.hair,
        eyes: eyes ?? this.eyes,
        clothing: clothing ?? this.clothing,
        condition: condition ?? this.condition,
        sensitivity: sensitivity ?? this.sensitivity,
        parts: parts ?? this.parts,
      );

  factory ArcadiaBodyState.fromJson(Map<String, dynamic> j) => ArcadiaBodyState(
        summary: (j['summary'] ?? '').toString(),
        height: (j['height'] ?? '').toString(),
        build: (j['build'] ?? '').toString(),
        skin: (j['skin'] ?? '').toString(),
        hair: (j['hair'] ?? '').toString(),
        eyes: (j['eyes'] ?? '').toString(),
        clothing: (j['clothing'] ?? '').toString(),
        condition: (j['condition'] ?? '').toString(),
        sensitivity: (j['sensitivity'] ?? '').toString(),
        parts: (j['parts'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => ArcadiaBodyPart.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'summary': summary,
        'height': height,
        'build': build,
        'skin': skin,
        'hair': hair,
        'eyes': eyes,
        'clothing': clothing,
        'condition': condition,
        'sensitivity': sensitivity,
        'parts': parts.map((e) => e.toJson()).toList(),
      };
}

@immutable
class ArcadiaRelationRecord {
  const ArcadiaRelationRecord({
    required this.id,
    required this.targetName,
    this.relationType = '相识',
    this.affinity = 0,
    this.attitude = '',
    this.summary = '',
    this.locked = false,
  });

  final String id;
  final String targetName;
  final String relationType;
  final int affinity;
  final String attitude;
  final String summary;
  final bool locked;

  ArcadiaRelationRecord copyWith({
    String? targetName,
    String? relationType,
    int? affinity,
    String? attitude,
    String? summary,
    bool? locked,
  }) =>
      ArcadiaRelationRecord(
        id: id,
        targetName: targetName ?? this.targetName,
        relationType: relationType ?? this.relationType,
        affinity: affinity ?? this.affinity,
        attitude: attitude ?? this.attitude,
        summary: summary ?? this.summary,
        locked: locked ?? this.locked,
      );

  factory ArcadiaRelationRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaRelationRecord(
        id: (j['id'] ?? '').toString(),
        targetName: (j['targetName'] ?? '').toString(),
        relationType: (j['relationType'] ?? '相识').toString(),
        affinity: (j['affinity'] as num?)?.toInt() ?? 0,
        attitude: (j['attitude'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'targetName': targetName,
        'relationType': relationType,
        'affinity': affinity,
        'attitude': attitude,
        'summary': summary,
        'locked': locked,
      };
}

@immutable
class ArcadiaTattooRecord {
  const ArcadiaTattooRecord({
    required this.id,
    required this.name,
    this.part = '未指定部位',
    this.kind = '普通纹身',
    this.effect = '',
    this.description = '',
    this.locked = false,
  });

  final String id;
  final String name;
  final String part;
  final String kind;
  final String effect;
  final String description;
  final bool locked;

  ArcadiaTattooRecord copyWith({
    String? name,
    String? part,
    String? kind,
    String? effect,
    String? description,
    bool? locked,
  }) =>
      ArcadiaTattooRecord(
        id: id,
        name: name ?? this.name,
        part: part ?? this.part,
        kind: kind ?? this.kind,
        effect: effect ?? this.effect,
        description: description ?? this.description,
        locked: locked ?? this.locked,
      );

  factory ArcadiaTattooRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaTattooRecord(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        part: (j['part'] ?? '未指定部位').toString(),
        kind: (j['kind'] ?? '普通纹身').toString(),
        effect: (j['effect'] ?? '').toString(),
        description: (j['description'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'part': part,
        'kind': kind,
        'effect': effect,
        'description': description,
        'locked': locked,
      };
}

@immutable
class ArcadiaModificationRecord {
  const ArcadiaModificationRecord({
    required this.id,
    required this.name,
    this.part = '全身',
    this.kind = '身体改造',
    this.state = '运行正常',
    this.effect = '',
    this.description = '',
    this.locked = false,
  });

  final String id;
  final String name;
  final String part;
  final String kind;
  final String state;
  final String effect;
  final String description;
  final bool locked;

  ArcadiaModificationRecord copyWith({
    String? name,
    String? part,
    String? kind,
    String? state,
    String? effect,
    String? description,
    bool? locked,
  }) =>
      ArcadiaModificationRecord(
        id: id,
        name: name ?? this.name,
        part: part ?? this.part,
        kind: kind ?? this.kind,
        state: state ?? this.state,
        effect: effect ?? this.effect,
        description: description ?? this.description,
        locked: locked ?? this.locked,
      );

  factory ArcadiaModificationRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaModificationRecord(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        part: (j['part'] ?? '全身').toString(),
        kind: (j['kind'] ?? '身体改造').toString(),
        state: (j['state'] ?? '运行正常').toString(),
        effect: (j['effect'] ?? '').toString(),
        description: (j['description'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'part': part,
        'kind': kind,
        'state': state,
        'effect': effect,
        'description': description,
        'locked': locked,
      };
}

@immutable
class ArcadiaRoleCharacter {
  const ArcadiaRoleCharacter({
    required this.id,
    required this.name,
    this.role = 'major',
    this.title = '',
    this.affinity = 0,
    this.relation = '',
    this.location = '',
    this.appearance = '',
    this.personality = '',
    this.statusTags = const <String>[],
    this.bio = '',
    this.currency = 0,
    this.locked = false,
    this.source = 'manual',
    this.overview = const ArcadiaCharacterOverview(),
    this.skills = const <ArcadiaSkillRecord>[],
    this.effects = const <ArcadiaEffectRecord>[],
    this.body = const ArcadiaBodyState(),
    this.relations = const <ArcadiaRelationRecord>[],
    this.tattoos = const <ArcadiaTattooRecord>[],
    this.modifications = const <ArcadiaModificationRecord>[],
    this.items = const <ArcadiaItemRecord>[],
  });

  final String id;
  final String name;
  final String role; // protagonist | favorite | major | minor
  final String title;
  final int affinity;
  final String relation;
  final String location;
  final String appearance;
  final String personality;
  final List<String> statusTags;
  final String bio;
  final int currency;
  final bool locked;
  final String source;
  final ArcadiaCharacterOverview overview;
  final List<ArcadiaSkillRecord> skills;
  final List<ArcadiaEffectRecord> effects;
  final ArcadiaBodyState body;
  final List<ArcadiaRelationRecord> relations;
  final List<ArcadiaTattooRecord> tattoos;
  final List<ArcadiaModificationRecord> modifications;
  final List<ArcadiaItemRecord> items;

  ArcadiaRoleCharacter copyWith({
    String? name,
    String? role,
    String? title,
    int? affinity,
    String? relation,
    String? location,
    String? appearance,
    String? personality,
    List<String>? statusTags,
    String? bio,
    int? currency,
    bool? locked,
    String? source,
    ArcadiaCharacterOverview? overview,
    List<ArcadiaSkillRecord>? skills,
    List<ArcadiaEffectRecord>? effects,
    ArcadiaBodyState? body,
    List<ArcadiaRelationRecord>? relations,
    List<ArcadiaTattooRecord>? tattoos,
    List<ArcadiaModificationRecord>? modifications,
    List<ArcadiaItemRecord>? items,
  }) =>
      ArcadiaRoleCharacter(
        id: id,
        name: name ?? this.name,
        role: role ?? this.role,
        title: title ?? this.title,
        affinity: affinity ?? this.affinity,
        relation: relation ?? this.relation,
        location: location ?? this.location,
        appearance: appearance ?? this.appearance,
        personality: personality ?? this.personality,
        statusTags: statusTags ?? this.statusTags,
        bio: bio ?? this.bio,
        currency: currency ?? this.currency,
        locked: locked ?? this.locked,
        source: source ?? this.source,
        overview: overview ?? this.overview,
        skills: skills ?? this.skills,
        effects: effects ?? this.effects,
        body: body ?? this.body,
        relations: relations ?? this.relations,
        tattoos: tattoos ?? this.tattoos,
        modifications: modifications ?? this.modifications,
        items: items ?? this.items,
      );

  factory ArcadiaRoleCharacter.fromJson(Map<String, dynamic> j) =>
      ArcadiaRoleCharacter(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        role: (j['role'] ?? 'major').toString(),
        title: (j['title'] ?? '').toString(),
        affinity: (j['affinity'] as num?)?.toInt() ?? 0,
        relation: (j['relation'] ?? '').toString(),
        location: (j['location'] ?? '').toString(),
        appearance: (j['appearance'] ?? '').toString(),
        personality: (j['personality'] ?? '').toString(),
        statusTags: (j['statusTags'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
        bio: (j['bio'] ?? '').toString(),
        currency: (j['currency'] as num?)?.toInt() ?? 0,
        locked: j['locked'] == true,
        source: (j['source'] ?? 'manual').toString(),
        overview: j['overview'] is Map
            ? ArcadiaCharacterOverview.fromJson(
                Map<String, dynamic>.from(j['overview'] as Map),
              )
            : const ArcadiaCharacterOverview(),
        skills: (j['skills'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => ArcadiaSkillRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        effects: (j['effects'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => ArcadiaEffectRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        body: j['body'] is Map
            ? ArcadiaBodyState.fromJson(
                Map<String, dynamic>.from(j['body'] as Map),
              )
            : const ArcadiaBodyState(),
        relations: (j['relations'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) =>
                ArcadiaRelationRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        tattoos: (j['tattoos'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => ArcadiaTattooRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        modifications: (j['modifications'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => ArcadiaModificationRecord.fromJson(
                  Map<String, dynamic>.from(e),
                ))
            .toList(),
        items: (j['items'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
              (e) => ArcadiaItemRecord.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'role': role,
        'title': title,
        'affinity': affinity,
        'relation': relation,
        'location': location,
        'appearance': appearance,
        'personality': personality,
        'statusTags': statusTags,
        'bio': bio,
        'currency': currency,
        'locked': locked,
        'source': source,
        'overview': overview.toJson(),
        'skills': skills.map((e) => e.toJson()).toList(),
        'effects': effects.map((e) => e.toJson()).toList(),
        'body': body.toJson(),
        'relations': relations.map((e) => e.toJson()).toList(),
        'tattoos': tattoos.map((e) => e.toJson()).toList(),
        'modifications': modifications.map((e) => e.toJson()).toList(),
        'items': items.map((e) => e.toJson()).toList(),
      };
}

// ─────────────── 任务与人物属性结算效果模型 ───────────────

@immutable
class ArcadiaQuestRewardEffect {
  const ArcadiaQuestRewardEffect({
    required this.id,
    required this.type,
    this.label = '',
    this.name = '',
    this.delta = 0,
    this.category = '',
    this.kind = '',
    this.part = '',
    this.level = '',
    this.state = '',
    this.duration = '',
    this.description = '',
    this.quality = '精良',
    this.quantity = 1,
  });

  final String id;
  final String type; // affinity|currency|attribute|skill|effect|body|tattoo|modification|item
  final String label;
  final String name;
  final int delta;
  final String category;
  final String kind;
  final String part;
  final String level;
  final String state;
  final String duration;
  final String description;
  final String quality;
  final int quantity;

  String get displayLabel {
    if (label.trim().isNotEmpty) return label.trim();
    final sign = delta >= 0 ? '+' : '';
    switch (type) {
      case 'affinity':
        return '好感度 $sign$delta';
      case 'currency':
        return '金钱 $sign$delta';
      case 'attribute':
        return '$name $sign$delta';
      case 'skill':
        return '技能「$name」${delta != 0 ? '$sign$delta%' : level}';
      case 'effect':
        return '效果「$name」';
      case 'body':
        return '身体·${part.isNotEmpty ? part : name}：$state';
      case 'tattoo':
        return '纹身「$name」';
      case 'modification':
        return '改造「$name」';
      case 'item':
        return '物品「$name」×$quantity';
      default:
        return name.isNotEmpty ? name : type;
    }
  }

  factory ArcadiaQuestRewardEffect.fromJson(Map<String, dynamic> j) =>
      ArcadiaQuestRewardEffect(
        id: (j['id'] ?? '').toString(),
        type: (j['type'] ?? 'attribute').toString(),
        label: (j['label'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        delta: (j['delta'] as num?)?.toInt() ?? 0,
        category: (j['category'] ?? '').toString(),
        kind: (j['kind'] ?? '').toString(),
        part: (j['part'] ?? '').toString(),
        level: (j['level'] ?? '').toString(),
        state: (j['state'] ?? '').toString(),
        duration: (j['duration'] ?? '').toString(),
        description: (j['description'] ?? '').toString(),
        quality: (j['quality'] ?? '精良').toString(),
        quantity: (j['quantity'] as num?)?.toInt() ?? 1,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'type': type,
        'label': displayLabel,
        'name': name,
        'delta': delta,
        'category': category,
        'kind': kind,
        'part': part,
        'level': level,
        'state': state,
        'duration': duration,
        'description': description,
        'quality': quality,
        'quantity': quantity,
      };
}

@immutable
class ArcadiaQuestRecord {
  const ArcadiaQuestRecord({
    required this.id,
    required this.title,
    this.rank = 'E',
    this.status = 'active',
    this.rewardDilong = 50,
    this.description = '',
    this.objectives = const <String>[],
    this.completionMode = 'manual',
    this.source = 'manual',
    this.sourceTaskId = '',
    this.category = '',
    this.ruleContent = '',
    this.targetCharacterId = '',
    this.targetCharacterName = '',
    this.rewardEffects = const <ArcadiaQuestRewardEffect>[],
    this.appliedChanges = const <String>[],
  });

  final String id;
  final String title;
  final String rank;
  final String status; // active | completed | claimed | failed
  final int rewardDilong;
  final String description;
  final List<String> objectives;
  final String completionMode;
  final String source; // manual | task_hall | ai
  final String sourceTaskId;
  final String category;
  final String ruleContent;
  final String targetCharacterId;
  final String targetCharacterName;
  final List<ArcadiaQuestRewardEffect> rewardEffects;
  final List<String> appliedChanges;

  ArcadiaQuestRecord copyWith({
    String? title,
    String? rank,
    String? status,
    int? rewardDilong,
    String? description,
    List<String>? objectives,
    String? source,
    String? sourceTaskId,
    String? category,
    String? ruleContent,
    String? targetCharacterId,
    String? targetCharacterName,
    List<ArcadiaQuestRewardEffect>? rewardEffects,
    List<String>? appliedChanges,
  }) =>
      ArcadiaQuestRecord(
        id: id,
        title: title ?? this.title,
        rank: rank ?? this.rank,
        status: status ?? this.status,
        rewardDilong: rewardDilong ?? this.rewardDilong,
        description: description ?? this.description,
        objectives: objectives ?? this.objectives,
        completionMode: completionMode,
        source: source ?? this.source,
        sourceTaskId: sourceTaskId ?? this.sourceTaskId,
        category: category ?? this.category,
        ruleContent: ruleContent ?? this.ruleContent,
        targetCharacterId: targetCharacterId ?? this.targetCharacterId,
        targetCharacterName: targetCharacterName ?? this.targetCharacterName,
        rewardEffects: rewardEffects ?? this.rewardEffects,
        appliedChanges: appliedChanges ?? this.appliedChanges,
      );

  factory ArcadiaQuestRecord.fromJson(Map<String, dynamic> j) =>
      ArcadiaQuestRecord(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        rank: (j['rank'] ?? 'E').toString(),
        status: (j['status'] ?? 'active').toString(),
        rewardDilong: (j['rewardDilong'] as num?)?.toInt() ?? 0,
        description: (j['description'] ?? '').toString(),
        objectives: (j['objectives'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
        completionMode: (j['completionMode'] ?? 'manual').toString(),
        source: (j['source'] ?? 'manual').toString(),
        sourceTaskId: (j['sourceTaskId'] ?? '').toString(),
        category: (j['category'] ?? '').toString(),
        ruleContent: (j['ruleContent'] ?? '').toString(),
        targetCharacterId: (j['targetCharacterId'] ?? '').toString(),
        targetCharacterName: (j['targetCharacterName'] ?? '').toString(),
        rewardEffects: (j['rewardEffects'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => ArcadiaQuestRewardEffect.fromJson(
                  Map<String, dynamic>.from(e),
                ))
            .toList(),
        appliedChanges: (j['appliedChanges'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.trim().isNotEmpty)
            .toList(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'rank': rank,
        'status': status,
        'rewardDilong': rewardDilong,
        'description': description,
        'objectives': objectives,
        'completionMode': completionMode,
        'source': source,
        'sourceTaskId': sourceTaskId,
        'category': category,
        'ruleContent': ruleContent,
        'targetCharacterId': targetCharacterId,
        'targetCharacterName': targetCharacterName,
        'rewardEffects': rewardEffects.map((e) => e.toJson()).toList(),
        'appliedChanges': appliedChanges,
      };
}

// ─────────────── 全量世界观状态模型 ───────────────

@immutable
class ArcadiaWorldLocation {
  const ArcadiaWorldLocation({
    required this.id,
    required this.name,
    this.region = '',
    this.kind = '地点',
    this.description = '',
    this.status = '已知',
    this.isCurrent = false,
    this.locked = false,
  });

  final String id;
  final String name;
  final String region;
  final String kind;
  final String description;
  final String status;
  final bool isCurrent;
  final bool locked;

  ArcadiaWorldLocation copyWith({
    String? name,
    String? region,
    String? kind,
    String? description,
    String? status,
    bool? isCurrent,
    bool? locked,
  }) =>
      ArcadiaWorldLocation(
        id: id,
        name: name ?? this.name,
        region: region ?? this.region,
        kind: kind ?? this.kind,
        description: description ?? this.description,
        status: status ?? this.status,
        isCurrent: isCurrent ?? this.isCurrent,
        locked: locked ?? this.locked,
      );

  factory ArcadiaWorldLocation.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldLocation(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        region: (j['region'] ?? '').toString(),
        kind: (j['kind'] ?? '地点').toString(),
        description: (j['description'] ?? '').toString(),
        status: (j['status'] ?? '已知').toString(),
        isCurrent: j['isCurrent'] == true,
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'region': region,
        'kind': kind,
        'description': description,
        'status': status,
        'isCurrent': isCurrent,
        'locked': locked,
      };
}

@immutable
class ArcadiaWorldFaction {
  const ArcadiaWorldFaction({
    required this.id,
    required this.name,
    this.stance = '中立',
    this.territory = '',
    this.leader = '',
    this.desc = '',
    this.locked = false,
  });

  final String id;
  final String name;
  final String stance;
  final String territory;
  final String leader;
  final String desc;
  final bool locked;

  ArcadiaWorldFaction copyWith({
    String? name,
    String? stance,
    String? territory,
    String? leader,
    String? desc,
    bool? locked,
  }) =>
      ArcadiaWorldFaction(
        id: id,
        name: name ?? this.name,
        stance: stance ?? this.stance,
        territory: territory ?? this.territory,
        leader: leader ?? this.leader,
        desc: desc ?? this.desc,
        locked: locked ?? this.locked,
      );

  factory ArcadiaWorldFaction.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldFaction(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        stance: (j['stance'] ?? '中立').toString(),
        territory: (j['territory'] ?? '').toString(),
        leader: (j['leader'] ?? '').toString(),
        desc: (j['desc'] ?? j['description'] ?? '').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'stance': stance,
        'territory': territory,
        'leader': leader,
        'desc': desc,
        'locked': locked,
      };
}

@immutable
class ArcadiaWorldLoreEntry {
  const ArcadiaWorldLoreEntry({
    required this.id,
    required this.title,
    this.category = '世界设定',
    this.summary = '',
    this.source = 'worldbook',
    this.locked = false,
  });

  final String id;
  final String title;
  final String category;
  final String summary;
  final String source;
  final bool locked;

  factory ArcadiaWorldLoreEntry.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldLoreEntry(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        category: (j['category'] ?? '世界设定').toString(),
        summary: (j['summary'] ?? j['content'] ?? '').toString(),
        source: (j['source'] ?? 'worldbook').toString(),
        locked: j['locked'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'category': category,
        'summary': summary,
        'source': source,
        'locked': locked,
      };
}

@immutable
class ArcadiaWorldEvent {
  const ArcadiaWorldEvent({
    required this.id,
    this.timeLabel = '',
    required this.title,
    this.impact = '',
    this.summary = '',
    this.source = 'memory',
  });

  final String id;
  final String timeLabel;
  final String title;
  final String impact;
  final String summary;
  final String source;

  factory ArcadiaWorldEvent.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldEvent(
        id: (j['id'] ?? '').toString(),
        timeLabel: (j['timeLabel'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        impact: (j['impact'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        source: (j['source'] ?? 'memory').toString(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'timeLabel': timeLabel,
        'title': title,
        'impact': impact,
        'summary': summary,
        'source': source,
      };
}

@immutable
class ArcadiaWorldCoverage {
  const ArcadiaWorldCoverage({
    this.worldbookCount = 0,
    this.worldbookEntriesTotal = 0,
    this.recognizedWorldEntries = 0,
    this.memoryEntriesTotal = 0,
    this.acuTablesCount = 0,
    this.lastSyncedAt = '',
  });

  final int worldbookCount;
  final int worldbookEntriesTotal;
  final int recognizedWorldEntries;
  final int memoryEntriesTotal;
  final int acuTablesCount;
  final String lastSyncedAt;

  factory ArcadiaWorldCoverage.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldCoverage(
        worldbookCount: (j['worldbookCount'] as num?)?.toInt() ?? 0,
        worldbookEntriesTotal:
            (j['worldbookEntriesTotal'] as num?)?.toInt() ?? 0,
        recognizedWorldEntries:
            (j['recognizedWorldEntries'] as num?)?.toInt() ?? 0,
        memoryEntriesTotal: (j['memoryEntriesTotal'] as num?)?.toInt() ?? 0,
        acuTablesCount: (j['acuTablesCount'] as num?)?.toInt() ?? 0,
        lastSyncedAt: (j['lastSyncedAt'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'worldbookCount': worldbookCount,
        'worldbookEntriesTotal': worldbookEntriesTotal,
        'recognizedWorldEntries': recognizedWorldEntries,
        'memoryEntriesTotal': memoryEntriesTotal,
        'acuTablesCount': acuTablesCount,
        'lastSyncedAt': lastSyncedAt,
      };
}

@immutable
class ArcadiaWorldState {
  const ArcadiaWorldState({
    this.dayLabel = '第1日 10:00',
    this.region = '起点城镇',
    this.visibility = '公开',
    this.weather = '微风晴朗',
    this.sceneDesc = '',
    this.presentCount = 1,
    this.worldName = '',
    this.era = '',
    this.overview = '',
    this.coreRules = const <String>[],
    this.locations = const <ArcadiaWorldLocation>[],
    this.factions = const <ArcadiaWorldFaction>[],
    this.loreEntries = const <ArcadiaWorldLoreEntry>[],
    this.worldEvents = const <ArcadiaWorldEvent>[],
    this.coverage = const ArcadiaWorldCoverage(),
  });

  final String dayLabel;
  final String region;
  final String visibility;
  final String weather;
  final String sceneDesc;
  final int presentCount;
  final String worldName;
  final String era;
  final String overview;
  final List<String> coreRules;
  final List<ArcadiaWorldLocation> locations;
  final List<ArcadiaWorldFaction> factions;
  final List<ArcadiaWorldLoreEntry> loreEntries;
  final List<ArcadiaWorldEvent> worldEvents;
  final ArcadiaWorldCoverage coverage;

  ArcadiaWorldState copyWith({
    String? dayLabel,
    String? region,
    String? visibility,
    String? weather,
    String? sceneDesc,
    int? presentCount,
    String? worldName,
    String? era,
    String? overview,
    List<String>? coreRules,
    List<ArcadiaWorldLocation>? locations,
    List<ArcadiaWorldFaction>? factions,
    List<ArcadiaWorldLoreEntry>? loreEntries,
    List<ArcadiaWorldEvent>? worldEvents,
    ArcadiaWorldCoverage? coverage,
  }) =>
      ArcadiaWorldState(
        dayLabel: dayLabel ?? this.dayLabel,
        region: region ?? this.region,
        visibility: visibility ?? this.visibility,
        weather: weather ?? this.weather,
        sceneDesc: sceneDesc ?? this.sceneDesc,
        presentCount: presentCount ?? this.presentCount,
        worldName: worldName ?? this.worldName,
        era: era ?? this.era,
        overview: overview ?? this.overview,
        coreRules: coreRules ?? this.coreRules,
        locations: locations ?? this.locations,
        factions: factions ?? this.factions,
        loreEntries: loreEntries ?? this.loreEntries,
        worldEvents: worldEvents ?? this.worldEvents,
        coverage: coverage ?? this.coverage,
      );

  factory ArcadiaWorldState.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldState(
        dayLabel: (j['dayLabel'] ?? '第1日 10:00').toString(),
        region: (j['region'] ?? '').toString(),
        visibility: (j['visibility'] ?? '公开').toString(),
        weather: (j['weather'] ?? '').toString(),
        sceneDesc: (j['sceneDesc'] ?? '').toString(),
        presentCount: (j['presentCount'] as num?)?.toInt() ?? 1,
        worldName: (j['worldName'] ?? '').toString(),
        era: (j['era'] ?? '').toString(),
        overview: (j['overview'] ?? '').toString(),
        coreRules: (j['coreRules'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.trim().isNotEmpty)
            .toList(),
        locations: (j['locations'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) =>
                ArcadiaWorldLocation.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        factions: (j['factions'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) =>
                ArcadiaWorldFaction.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        loreEntries: (j['loreEntries'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) =>
                ArcadiaWorldLoreEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        worldEvents: (j['worldEvents'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
                (e) => ArcadiaWorldEvent.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        coverage: j['coverage'] is Map
            ? ArcadiaWorldCoverage.fromJson(
                Map<String, dynamic>.from(j['coverage'] as Map),
              )
            : const ArcadiaWorldCoverage(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'dayLabel': dayLabel,
        'region': region,
        'visibility': visibility,
        'weather': weather,
        'sceneDesc': sceneDesc,
        'presentCount': presentCount,
        'worldName': worldName,
        'era': era,
        'overview': overview,
        'coreRules': coreRules,
        'locations': locations.map((e) => e.toJson()).toList(),
        'factions': factions.map((e) => e.toJson()).toList(),
        'loreEntries': loreEntries.map((e) => e.toJson()).toList(),
        'worldEvents': worldEvents.map((e) => e.toJson()).toList(),
        'coverage': coverage.toJson(),
      };
}

@immutable
class ArcadiaSessionState {
  const ArcadiaSessionState({
    this.enabled = false,
    this.injectToPrompt = true,
    this.injectResidentEntries = true,
    this.currencyUnit = '加隆',
    this.selectedCharacterId = '',
    this.world = const ArcadiaWorldState(),
    this.characters = const <ArcadiaRoleCharacter>[],
    this.quests = const <ArcadiaQuestRecord>[],
    this.notes = '',
  });

  final bool enabled;
  final bool injectToPrompt;
  final bool injectResidentEntries;
  final String currencyUnit;
  final String selectedCharacterId;
  final ArcadiaWorldState world;
  final List<ArcadiaRoleCharacter> characters;
  final List<ArcadiaQuestRecord> quests;
  final String notes;

  ArcadiaRoleCharacter? get selectedCharacter {
    if (characters.isEmpty) return null;
    for (final c in characters) {
      if (c.id == selectedCharacterId) return c;
    }
    return characters.first;
  }

  ArcadiaSessionState copyWith({
    bool? enabled,
    bool? injectToPrompt,
    bool? injectResidentEntries,
    String? currencyUnit,
    String? selectedCharacterId,
    ArcadiaWorldState? world,
    List<ArcadiaRoleCharacter>? characters,
    List<ArcadiaQuestRecord>? quests,
    String? notes,
  }) =>
      ArcadiaSessionState(
        enabled: enabled ?? this.enabled,
        injectToPrompt: injectToPrompt ?? this.injectToPrompt,
        injectResidentEntries:
            injectResidentEntries ?? this.injectResidentEntries,
        currencyUnit: currencyUnit ?? this.currencyUnit,
        selectedCharacterId: selectedCharacterId ?? this.selectedCharacterId,
        world: world ?? this.world,
        characters: characters ?? this.characters,
        quests: quests ?? this.quests,
        notes: notes ?? this.notes,
      );

  factory ArcadiaSessionState.fromJson(Map<String, dynamic> j) =>
      ArcadiaSessionState(
        enabled: j['enabled'] == true,
        injectToPrompt: j['injectToPrompt'] != false,
        injectResidentEntries: j['injectResidentEntries'] != false,
        currencyUnit: (j['currencyUnit'] ?? '加隆').toString(),
        selectedCharacterId: (j['selectedCharacterId'] ?? '').toString(),
        world: j['world'] is Map
            ? ArcadiaWorldState.fromJson(
                Map<String, dynamic>.from(j['world'] as Map),
              )
            : const ArcadiaWorldState(),
        characters: (j['characters'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
              (e) =>
                  ArcadiaRoleCharacter.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList(),
        quests: (j['quests'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
              (e) => ArcadiaQuestRecord.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList(),
        notes: (j['notes'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'injectToPrompt': injectToPrompt,
        'injectResidentEntries': injectResidentEntries,
        'currencyUnit': currencyUnit,
        'selectedCharacterId': selectedCharacterId,
        'world': world.toJson(),
        'characters': characters.map((e) => e.toJson()).toList(),
        'quests': quests.map((e) => e.toJson()).toList(),
        'notes': notes,
      };
}

@immutable
class ArcadiaWorkshopItem {
  const ArcadiaWorkshopItem({
    required this.id,
    required this.name,
    this.scope = 'workshop',
    this.source = 'local',
    this.authorName = '',
    this.isMine = false,
    this.productCategory = '道具',
    this.itemType = '特殊道具',
    this.quality = '普通',
    this.tags = const <String>[],
    this.pointPrice = 0,
    this.redeemPrice = 0,
    this.worldName = '阿卡狄亚',
    this.summary = '',
    this.rawContent = '',
    this.likesCount = 0,
    this.dislikesCount = 0,
    this.downloadsCount = 0,
    this.collectionsCount = 0,
    this.myVote = '',
    this.owned = false,
    this.favorite = false,
    this.updatedAt = '',
    this.package = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String scope;
  final String source;
  final String authorName;
  final bool isMine;
  final String productCategory;
  final String itemType;
  final String quality;
  final List<String> tags;
  final int pointPrice;
  final int redeemPrice;
  final String worldName;
  final String summary;
  final String rawContent;
  final int likesCount;
  final int dislikesCount;
  final int downloadsCount;
  final int collectionsCount;
  final String myVote;
  final bool owned;
  final bool favorite;
  final String updatedAt;
  final Map<String, dynamic> package;

  /// 是否为从原插件服收录后永久保存在本地市场的离线副本
  bool get isLocalCached => source == 'local_cached';

  Map<String, dynamic> get _pkgItem => package['item'] is Map
      ? Map<String, dynamic>.from(package['item'] as Map)
      : const <String, dynamic>{};

  Map<String, dynamic> get _pkgDisplay => package['display'] is Map
      ? Map<String, dynamic>.from(package['display'] as Map)
      : const <String, dynamic>{};

  Map<String, dynamic> get _pkgLore => package['lore'] is Map
      ? Map<String, dynamic>.from(package['lore'] as Map)
      : const <String, dynamic>{};

  /// 完整可读描述（优先取 package.display.description，其次 summary / rawContent）
  String get detailDescription {
    final desc = (_pkgDisplay['description'] ?? '').toString().trim();
    if (desc.isNotEmpty) return desc;
    final dispSum = (_pkgDisplay['summary'] ?? '').toString().trim();
    if (dispSum.isNotEmpty) return dispSum;
    if (summary.trim().isNotEmpty) return summary.trim();
    return displayRawContent;
  }

  /// 核心效果清单
  List<String> get effectLines {
    final raw = _pkgItem['effect'] ?? _pkgItem['effects'];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return raw
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const <String>[];
  }

  String get mechanismUsage =>
      (_pkgLore['mechanism_usage'] ?? _pkgLore['usage'] ?? '').toString().trim();

  String get originText => (_pkgLore['origin'] ?? '').toString().trim();

  String get roleplayScenarios =>
      (_pkgLore['roleplay_scenarios'] ?? '').toString().trim();

  String get triggerKeywords =>
      (_pkgLore['trigger_keywords'] ?? '').toString().trim();

  String get displayRawContent {
    if (rawContent.trim().isNotEmpty) return rawContent.trim();
    final loreRaw = (_pkgLore['raw_content'] ?? '').toString().trim();
    return loreRaw;
  }

  ArcadiaWorkshopItem copyWith({
    String? summary,
    String? rawContent,
    Map<String, dynamic>? package,
    int? likesCount,
    int? dislikesCount,
    int? downloadsCount,
    int? collectionsCount,
    String? myVote,
    bool? owned,
    bool? favorite,
  }) =>
      ArcadiaWorkshopItem(
        id: id,
        name: name,
        scope: scope,
        source: source,
        authorName: authorName,
        isMine: isMine,
        productCategory: productCategory,
        itemType: itemType,
        quality: quality,
        tags: tags,
        pointPrice: pointPrice,
        redeemPrice: redeemPrice,
        worldName: worldName,
        summary: summary ?? this.summary,
        rawContent: rawContent ?? this.rawContent,
        likesCount: likesCount ?? this.likesCount,
        dislikesCount: dislikesCount ?? this.dislikesCount,
        downloadsCount: downloadsCount ?? this.downloadsCount,
        collectionsCount: collectionsCount ?? this.collectionsCount,
        myVote: myVote ?? this.myVote,
        owned: owned ?? this.owned,
        favorite: favorite ?? this.favorite,
        updatedAt: updatedAt,
        package: package ?? this.package,
      );

  factory ArcadiaWorkshopItem.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorkshopItem(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        scope: (j['scope'] ?? 'workshop').toString(),
        source: (j['source'] ?? 'local').toString(),
        authorName: (j['authorName'] ?? '').toString(),
        isMine: j['isMine'] == true,
        productCategory: (j['productCategory'] ?? '道具').toString(),
        itemType: (j['itemType'] ?? '特殊道具').toString(),
        quality: (j['quality'] ?? '普通').toString(),
        tags: (j['tags'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
        pointPrice: (j['pointPrice'] as num?)?.toInt() ?? 0,
        redeemPrice: (j['redeemPrice'] as num?)?.toInt() ?? 0,
        worldName: (j['worldName'] ?? '阿卡狄亚').toString(),
        summary: (j['summary'] ?? '').toString(),
        rawContent: (j['rawContent'] ?? j['content'] ?? '').toString(),
        likesCount: (j['likesCount'] as num?)?.toInt() ?? 0,
        dislikesCount: (j['dislikesCount'] as num?)?.toInt() ?? 0,
        downloadsCount: (j['downloadsCount'] as num?)?.toInt() ?? 0,
        collectionsCount: (j['collectionsCount'] as num?)?.toInt() ?? 0,
        myVote: (j['myVote'] ?? '').toString(),
        owned: j['owned'] == true,
        favorite: j['favorite'] == true,
        updatedAt: (j['updatedAt'] ?? '').toString(),
        package: j['package'] is Map
            ? Map<String, dynamic>.from(j['package'] as Map)
            : const <String, dynamic>{},
      );

  Map<String, dynamic> toExternalSnapshot() => <String, dynamic>{
        'id': id,
        'name': name,
        'authorName': authorName,
        'scope': scope,
        'productCategory': productCategory,
        'itemType': itemType,
        'quality': quality,
        'pointPrice': pointPrice,
        'redeemPrice': redeemPrice,
        'worldName': worldName,
        'summary': summary,
        'rawContent': rawContent,
        'updatedAt': updatedAt,
        'package': package,
      };
}

@immutable
class ArcadiaChannelMessageItem {
  const ArcadiaChannelMessageItem({
    required this.id,
    required this.identityMode,
    required this.displayName,
    this.worldLabel = '',
    this.titleBadge = '',
    this.shortCode = '',
    this.activeLabel = '',
    required this.content,
    this.isMine = false,
    this.createdAt = '',
  });

  final String id;
  final String identityMode;
  final String displayName;
  final String worldLabel;
  final String titleBadge;
  final String shortCode;
  final String activeLabel;
  final String content;
  final bool isMine;
  final String createdAt;

  factory ArcadiaChannelMessageItem.fromJson(Map<String, dynamic> j) =>
      ArcadiaChannelMessageItem(
        id: (j['id'] ?? '').toString(),
        identityMode: (j['identityMode'] ?? 'character').toString(),
        displayName: (j['displayName'] ?? '旅人').toString(),
        worldLabel: (j['worldLabel'] ?? '').toString(),
        titleBadge: (j['titleBadge'] ?? '').toString(),
        shortCode: (j['shortCode'] ?? '').toString(),
        activeLabel: (j['activeLabel'] ?? '').toString(),
        content: (j['content'] ?? '').toString(),
        isMine: j['isMine'] == true,
        createdAt: (j['createdAt'] ?? '').toString(),
      );
}
