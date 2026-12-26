import 'package:flutter/material.dart';
import '../../characters/domain/character.dart';

/// 酒馆世界书加载分区模式（静态常驻区 vs 动态关键词按需触发区）
enum WorldbookLoadMode {
  hybrid('hybrid', '按词条规则', '混合', '蓝灯常驻放静态区，绿灯关键词按需触发'),
  constant('constant', '静态区常驻', '静态区', '全书放入 System 静态前缀区，每轮稳定常驻'),
  selective('selective', '按需触发', '动态区', '仅对话命中关键词时才按需加载至动态区');

  const WorldbookLoadMode(
    this.apiValue,
    this.label,
    this.shortLabel,
    this.description,
  );

  final String apiValue;
  final String label;
  final String shortLabel;
  final String description;

  static WorldbookLoadMode fromApi(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'constant':
        return WorldbookLoadMode.constant;
      case 'selective':
        return WorldbookLoadMode.selective;
      default:
        return WorldbookLoadMode.hybrid;
    }
  }
}

/// 世界书单条词条设定
@immutable
class WorldbookEntryModel {
  const WorldbookEntryModel({
    required this.id,
    required this.title,
    required this.keywords,
    required this.content,
    this.isConstant = false,
    this.secondaryKeywords = '',
    this.selectiveLogic = 0,
    this.order = 100,
    this.enabled = true,
  });

  final String id;
  final String title;
  final String keywords; // 逗号分隔的触发关键词
  final String content; // 注入上下文的世界观/角色细节正文
  final bool isConstant; // true=蓝灯常驻(静态区), false=绿灯按需触发(动态区)
  final String secondaryKeywords;
  final int selectiveLogic;
  final int order;
  final bool enabled;

  WorldbookEntryModel copyWith({
    String? title,
    String? keywords,
    String? content,
    bool? isConstant,
    String? secondaryKeywords,
    int? selectiveLogic,
    int? order,
    bool? enabled,
  }) {
    return WorldbookEntryModel(
      id: id,
      title: title ?? this.title,
      keywords: keywords ?? this.keywords,
      content: content ?? this.content,
      isConstant: isConstant ?? this.isConstant,
      secondaryKeywords: secondaryKeywords ?? this.secondaryKeywords,
      selectiveLogic: selectiveLogic ?? this.selectiveLogic,
      order: order ?? this.order,
      enabled: enabled ?? this.enabled,
    );
  }
}

/// 世界书库或个人书架中的完整「角色世界书」资源包
@immutable
class WorldbookPackageModel {
  const WorldbookPackageModel({
    required this.id,
    required this.title,
    required this.author,
    required this.summary,
    required this.coverAsset,
    required this.accentColor,
    required this.tags,
    required this.entries,
    required this.downloadsCount,
    this.entriesCountOverride,
    this.constantCountOverride,
    this.selectiveCountOverride,
    this.entriesLoaded = true,
    this.bundledCharacter,
    this.isOfficial = true,
    this.isPrivate = false,
    this.targetGender = 'male',
  });

  final String id;
  final String title;
  final String author;
  final String summary;
  final String coverAsset;
  final Color accentColor;
  final List<String> tags;
  final List<WorldbookEntryModel> entries;
  final int downloadsCount;
  final int? entriesCountOverride;
  final int? constantCountOverride;
  final int? selectiveCountOverride;
  /// false 表示列表接口按 lite 模式加载，点击查看详情时再按需拉取完整词条
  final bool entriesLoaded;
  final CharacterCardModel? bundledCharacter; // 可选配套新角色（下载世界书时可同步领入书架）
  final bool isOfficial;
  final bool isPrivate; // true 表示用户个人导入的私有世界书
  final String targetGender; // "male" | "female" | "all"

  int get effectiveEntriesCount =>
      entries.isNotEmpty ? entries.length : (entriesCountOverride ?? 0);

  int get constantCount => entries.isNotEmpty
      ? entries.where((e) => e.enabled && e.isConstant).length
      : (constantCountOverride ?? 0);

  int get selectiveCount => entries.isNotEmpty
      ? entries.where((e) => e.enabled && !e.isConstant).length
      : (selectiveCountOverride ?? 0);

  WorldbookPackageModel copyWith({
    List<WorldbookEntryModel>? entries,
    int? entriesCountOverride,
    int? constantCountOverride,
    int? selectiveCountOverride,
    bool? entriesLoaded,
    int? downloadsCount,
    bool? isPrivate,
    String? targetGender,
  }) {
    return WorldbookPackageModel(
      id: id,
      title: title,
      author: author,
      summary: summary,
      coverAsset: coverAsset,
      accentColor: accentColor,
      tags: tags,
      entries: entries ?? this.entries,
      downloadsCount: downloadsCount ?? this.downloadsCount,
      entriesCountOverride: entriesCountOverride ?? this.entriesCountOverride,
      constantCountOverride:
          constantCountOverride ?? this.constantCountOverride,
      selectiveCountOverride:
          selectiveCountOverride ?? this.selectiveCountOverride,
      entriesLoaded: entriesLoaded ?? this.entriesLoaded,
      bundledCharacter: bundledCharacter,
      isOfficial: isOfficial,
      isPrivate: isPrivate ?? this.isPrivate,
      targetGender: targetGender ?? this.targetGender,
    );
  }
}


@immutable
class WorldbookSimulatedEntry {
  const WorldbookSimulatedEntry({
    required this.id,
    required this.title,
    required this.zone,
    required this.matchedKeyword,
    required this.recursionDepth,
    required this.tokens,
    required this.chars,
    required this.excerpt,
    this.reason = '',
  });

  final String id;
  final String title;
  final String zone;
  final String matchedKeyword;
  final int recursionDepth;
  final int tokens;
  final int chars;
  final String excerpt;
  final String reason;

  bool get isStatic => zone == 'static';

  factory WorldbookSimulatedEntry.fromJson(Map<String, dynamic> json) {
    return WorldbookSimulatedEntry(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '未命名设定').toString(),
      zone: (json['zone'] ?? 'dynamic').toString(),
      matchedKeyword: (json['matchedKeyword'] ?? '').toString(),
      recursionDepth: (json['recursionDepth'] as num?)?.toInt() ?? 0,
      tokens: (json['tokens'] as num?)?.toInt() ?? 0,
      chars: (json['chars'] as num?)?.toInt() ?? 0,
      excerpt: (json['excerpt'] ?? '').toString(),
      reason: (json['reason'] ?? '').toString(),
    );
  }
}

@immutable
class WorldbookSimulationResult {
  const WorldbookSimulationResult({
    required this.matchedEntries,
    required this.skippedEntries,
    required this.staticCount,
    required this.dynamicCount,
    required this.totalEntries,
    required this.estimatedTokens,
    required this.tokenBudget,
  });

  final List<WorldbookSimulatedEntry> matchedEntries;
  final List<WorldbookSimulatedEntry> skippedEntries;
  final int staticCount;
  final int dynamicCount;
  final int totalEntries;
  final int estimatedTokens;
  final int tokenBudget;

  factory WorldbookSimulationResult.fromJson(Map<String, dynamic> json) {
    final rawMatched = json['matchedEntries'];
    final rawSkipped = json['skippedEntries'];
    return WorldbookSimulationResult(
      matchedEntries: rawMatched is List
          ? rawMatched
              .whereType<Map<String, dynamic>>()
              .map(WorldbookSimulatedEntry.fromJson)
              .toList()
          : const [],
      skippedEntries: rawSkipped is List
          ? rawSkipped
              .whereType<Map<String, dynamic>>()
              .map(WorldbookSimulatedEntry.fromJson)
              .toList()
          : const [],
      staticCount: (json['staticCount'] as num?)?.toInt() ?? 0,
      dynamicCount: (json['dynamicCount'] as num?)?.toInt() ?? 0,
      totalEntries: (json['totalEntries'] as num?)?.toInt() ?? 0,
      estimatedTokens: (json['estimatedTokens'] as num?)?.toInt() ?? 0,
      tokenBudget: (json['tokenBudget'] as num?)?.toInt() ?? 16384,
    );
  }
}
