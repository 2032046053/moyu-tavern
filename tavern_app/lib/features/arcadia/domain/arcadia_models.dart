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
      );

  factory ArcadiaCreatorProfile.fromJson(Map<String, dynamic> j) {
    final rawTitles = j['titles'] as List<dynamic>? ?? const [];
    final qstats = j['questStats'] is Map
        ? Map<String, dynamic>.from(j['questStats'] as Map)
        : const <String, dynamic>{};
    final rawRanks = qstats['byRank'] is Map
        ? Map<String, dynamic>.from(qstats['byRank'] as Map)
        : const <String, dynamic>{};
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
      externalServerUrl: (j['externalServerUrl'] ?? '').toString(),
      hasExternalToken: j['hasExternalToken'] == true,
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
        'items': items.map((e) => e.toJson()).toList(),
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
  });

  final String id;
  final String title;
  final String rank;
  final String status; // active | completed | claimed | failed
  final int rewardDilong;
  final String description;
  final List<String> objectives;
  final String completionMode;

  ArcadiaQuestRecord copyWith({
    String? title,
    String? rank,
    String? status,
    int? rewardDilong,
    String? description,
    List<String>? objectives,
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
    this.factions = const <dynamic>[],
  });

  final String dayLabel;
  final String region;
  final String visibility;
  final String weather;
  final String sceneDesc;
  final int presentCount;
  final List<dynamic> factions;

  ArcadiaWorldState copyWith({
    String? dayLabel,
    String? region,
    String? visibility,
    String? weather,
    String? sceneDesc,
    int? presentCount,
    List<dynamic>? factions,
  }) =>
      ArcadiaWorldState(
        dayLabel: dayLabel ?? this.dayLabel,
        region: region ?? this.region,
        visibility: visibility ?? this.visibility,
        weather: weather ?? this.weather,
        sceneDesc: sceneDesc ?? this.sceneDesc,
        presentCount: presentCount ?? this.presentCount,
        factions: factions ?? this.factions,
      );

  factory ArcadiaWorldState.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorldState(
        dayLabel: (j['dayLabel'] ?? '第1日 10:00').toString(),
        region: (j['region'] ?? '').toString(),
        visibility: (j['visibility'] ?? '公开').toString(),
        weather: (j['weather'] ?? '').toString(),
        sceneDesc: (j['sceneDesc'] ?? '').toString(),
        presentCount: (j['presentCount'] as num?)?.toInt() ?? 1,
        factions: j['factions'] is List
            ? List<dynamic>.from(j['factions'] as List)
            : const <dynamic>[],
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'dayLabel': dayLabel,
        'region': region,
        'visibility': visibility,
        'weather': weather,
        'sceneDesc': sceneDesc,
        'presentCount': presentCount,
        'factions': factions,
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
    this.likesCount = 0,
    this.dislikesCount = 0,
    this.downloadsCount = 0,
    this.collectionsCount = 0,
    this.myVote = '',
    this.owned = false,
    this.favorite = false,
    this.package = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String scope;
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
  final int likesCount;
  final int dislikesCount;
  final int downloadsCount;
  final int collectionsCount;
  final String myVote;
  final bool owned;
  final bool favorite;
  final Map<String, dynamic> package;

  ArcadiaWorkshopItem copyWith({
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
        authorName: authorName,
        isMine: isMine,
        productCategory: productCategory,
        itemType: itemType,
        quality: quality,
        tags: tags,
        pointPrice: pointPrice,
        redeemPrice: redeemPrice,
        worldName: worldName,
        summary: summary,
        likesCount: likesCount ?? this.likesCount,
        dislikesCount: dislikesCount ?? this.dislikesCount,
        downloadsCount: downloadsCount ?? this.downloadsCount,
        collectionsCount: collectionsCount ?? this.collectionsCount,
        myVote: myVote ?? this.myVote,
        owned: owned ?? this.owned,
        favorite: favorite ?? this.favorite,
        package: package,
      );

  factory ArcadiaWorkshopItem.fromJson(Map<String, dynamic> j) =>
      ArcadiaWorkshopItem(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        scope: (j['scope'] ?? 'workshop').toString(),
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
        likesCount: (j['likesCount'] as num?)?.toInt() ?? 0,
        dislikesCount: (j['dislikesCount'] as num?)?.toInt() ?? 0,
        downloadsCount: (j['downloadsCount'] as num?)?.toInt() ?? 0,
        collectionsCount: (j['collectionsCount'] as num?)?.toInt() ?? 0,
        myVote: (j['myVote'] ?? '').toString(),
        owned: j['owned'] == true,
        favorite: j['favorite'] == true,
        package: j['package'] is Map
            ? Map<String, dynamic>.from(j['package'] as Map)
            : const <String, dynamic>{},
      );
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
