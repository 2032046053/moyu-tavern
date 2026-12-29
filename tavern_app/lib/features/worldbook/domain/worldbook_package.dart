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

/// 世界书单条词条设定（完整支持 SillyTavern 高级预算与递归标志）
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
    this.ignoreBudget = false,
    this.excludeRecursion = false,
    this.preventRecursion = false,
    this.delayUntilRecursion = false,
    this.selective = true,
    this.caseSensitive,
    this.matchWholeWords,
    this.entryScanDepth,
    this.skillSummary = '',
    this.triggerWhen = '',
    this.skillSource = '',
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
  final bool ignoreBudget;
  final bool excludeRecursion;
  final bool preventRecursion;
  final bool delayUntilRecursion;
  final bool selective;
  final bool? caseSensitive;
  final bool? matchWholeWords;
  final int? entryScanDepth;
  final String skillSummary;
  final String triggerWhen;
  final String skillSource;

  /// 估算单条词条大致 Token 数（与后端中英混合估算近似）
  int get estimatedTokens {
    final text = content.trim();
    if (text.isEmpty) return 0;
    var cjk = 0;
    for (final code in text.runes) {
      if ((code >= 0x4E00 && code <= 0x9FFF) ||
          (code >= 0x3000 && code <= 0x303F)) {
        cjk++;
      }
    }
    final other = text.length - cjk;
    return (cjk / 1.45 + other / 3.8).floor() + 1;
  }

  Map<String, dynamic> toApiJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'keywords': keywords,
        'secondaryKeywords': secondaryKeywords,
        'selectiveLogic': selectiveLogic,
        'content': content,
        'isConstant': isConstant,
        'order': order,
        'enabled': enabled,
        'ignoreBudget': ignoreBudget,
        'excludeRecursion': excludeRecursion,
        'preventRecursion': preventRecursion,
        'delayUntilRecursion': delayUntilRecursion,
        'selective': selective,
        if (caseSensitive != null) 'caseSensitive': caseSensitive,
        if (matchWholeWords != null) 'matchWholeWords': matchWholeWords,
        if (entryScanDepth != null) 'entryScanDepth': entryScanDepth,
        if (skillSummary.isNotEmpty) 'skillSummary': skillSummary,
        if (triggerWhen.isNotEmpty) 'triggerWhen': triggerWhen,
        if (skillSource.isNotEmpty) 'skillSource': skillSource,
      };

  WorldbookEntryModel copyWith({
    String? id,
    String? title,
    String? keywords,
    String? content,
    bool? isConstant,
    String? secondaryKeywords,
    int? selectiveLogic,
    int? order,
    bool? enabled,
    bool? ignoreBudget,
    bool? excludeRecursion,
    bool? preventRecursion,
    bool? delayUntilRecursion,
    bool? selective,
    bool? caseSensitive,
    bool clearCaseSensitive = false,
    bool? matchWholeWords,
    bool clearMatchWholeWords = false,
    int? entryScanDepth,
    bool clearEntryScanDepth = false,
    String? skillSummary,
    String? triggerWhen,
    String? skillSource,
  }) {
    return WorldbookEntryModel(
      id: id ?? this.id,
      title: title ?? this.title,
      keywords: keywords ?? this.keywords,
      content: content ?? this.content,
      isConstant: isConstant ?? this.isConstant,
      secondaryKeywords: secondaryKeywords ?? this.secondaryKeywords,
      selectiveLogic: selectiveLogic ?? this.selectiveLogic,
      order: order ?? this.order,
      enabled: enabled ?? this.enabled,
      ignoreBudget: ignoreBudget ?? this.ignoreBudget,
      excludeRecursion: excludeRecursion ?? this.excludeRecursion,
      preventRecursion: preventRecursion ?? this.preventRecursion,
      delayUntilRecursion: delayUntilRecursion ?? this.delayUntilRecursion,
      selective: selective ?? this.selective,
      caseSensitive:
          clearCaseSensitive ? null : (caseSensitive ?? this.caseSensitive),
      matchWholeWords: clearMatchWholeWords
          ? null
          : (matchWholeWords ?? this.matchWholeWords),
      entryScanDepth:
          clearEntryScanDepth ? null : (entryScanDepth ?? this.entryScanDepth),
      skillSummary: skillSummary ?? this.skillSummary,
      triggerWhen: triggerWhen ?? this.triggerWhen,
      skillSource: skillSource ?? this.skillSource,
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
    this.canEdit = false,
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
  final bool canEdit; // true 表示当前账号可直接编辑保存
  final String targetGender; // "male" | "female" | "all"

  bool get effectiveCanEdit => canEdit || isPrivate;

  int get effectiveEntriesCount =>
      entries.isNotEmpty ? entries.length : (entriesCountOverride ?? 0);

  int get constantCount => entries.isNotEmpty
      ? entries.where((e) => e.enabled && e.isConstant).length
      : (constantCountOverride ?? 0);

  int get selectiveCount => entries.isNotEmpty
      ? entries.where((e) => e.enabled && !e.isConstant).length
      : (selectiveCountOverride ?? 0);

  WorldbookPackageModel copyWith({
    String? title,
    String? summary,
    List<String>? tags,
    List<WorldbookEntryModel>? entries,
    int? entriesCountOverride,
    int? constantCountOverride,
    int? selectiveCountOverride,
    bool? entriesLoaded,
    int? downloadsCount,
    bool? isPrivate,
    bool? canEdit,
    String? targetGender,
  }) {
    return WorldbookPackageModel(
      id: id,
      title: title ?? this.title,
      author: author,
      summary: summary ?? this.summary,
      coverAsset: coverAsset,
      accentColor: accentColor,
      tags: tags ?? this.tags,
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
      canEdit: canEdit ?? this.canEdit,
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

/// 世界书体检检测单条问题发现
@immutable
class WorldbookDiagnosticIssue {
  const WorldbookDiagnosticIssue({
    required this.severity,
    required this.code,
    required this.title,
    required this.detail,
    required this.suggestion,
    this.entryId = '',
    this.entryTitle = '',
  });

  final String severity; // error | warning | info
  final String code;
  final String title;
  final String detail;
  final String suggestion;
  final String entryId;
  final String entryTitle;

  bool get isError => severity == 'error';
  bool get isWarning => severity == 'warning';

  factory WorldbookDiagnosticIssue.fromJson(Map<String, dynamic> json) {
    return WorldbookDiagnosticIssue(
      severity: (json['severity'] ?? 'info').toString(),
      code: (json['code'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      detail: (json['detail'] ?? '').toString(),
      suggestion: (json['suggestion'] ?? '').toString(),
      entryId: (json['entryId'] ?? '').toString(),
      entryTitle: (json['entryTitle'] ?? '').toString(),
    );
  }
}

/// 世界书大词条体量排行项
@immutable
class WorldbookHeavyEntry {
  const WorldbookHeavyEntry({
    required this.id,
    required this.title,
    required this.zone,
    required this.tokens,
    required this.chars,
    required this.enabled,
    required this.ignoreBudget,
    required this.keywords,
    required this.exceedsBudget,
  });

  final String id;
  final String title;
  final String zone;
  final int tokens;
  final int chars;
  final bool enabled;
  final bool ignoreBudget;
  final String keywords;
  final bool exceedsBudget;

  bool get isStatic => zone == 'static';

  factory WorldbookHeavyEntry.fromJson(Map<String, dynamic> json) {
    return WorldbookHeavyEntry(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '未命名词条').toString(),
      zone: (json['zone'] ?? 'dynamic').toString(),
      tokens: (json['tokens'] as num?)?.toInt() ?? 0,
      chars: (json['chars'] as num?)?.toInt() ?? 0,
      enabled: json['enabled'] != false,
      ignoreBudget: json['ignoreBudget'] == true,
      keywords: (json['keywords'] ?? '').toString(),
      exceedsBudget: json['exceedsBudget'] == true,
    );
  }
}

/// 世界书体检检测完整报告（静态审计 + 预算评估 + 可选会话实况检测）
@immutable
class WorldbookDiagnosticReport {
  const WorldbookDiagnosticReport({
    required this.worldbookId,
    required this.title,
    required this.score,
    required this.status,
    required this.totalEntries,
    required this.enabledEntries,
    required this.disabledEntries,
    required this.staticCount,
    required this.staticTokens,
    required this.dynamicCount,
    required this.dynamicTokens,
    required this.totalTokens,
    required this.tokenBudget,
    required this.scanDepth,
    required this.bookLoadMode,
    required this.recursive,
    required this.maxSingleEntryTokens,
    required this.maxSingleEntryTitle,
    required this.maxSingleEntryId,
    required this.errorCount,
    required this.warningCount,
    required this.issues,
    required this.topHeavyEntries,
    this.liveCheck,
    this.sessionBindingInfo,
  });

  final String worldbookId;
  final String title;
  final int score;
  final String status; // healthy | warning | error
  final int totalEntries;
  final int enabledEntries;
  final int disabledEntries;
  final int staticCount;
  final int staticTokens;
  final int dynamicCount;
  final int dynamicTokens;
  final int totalTokens;
  final int tokenBudget;
  final int scanDepth;
  final String bookLoadMode;
  final bool recursive;
  final int maxSingleEntryTokens;
  final String maxSingleEntryTitle;
  final String maxSingleEntryId;
  final int errorCount;
  final int warningCount;
  final List<WorldbookDiagnosticIssue> issues;
  final List<WorldbookHeavyEntry> topHeavyEntries;
  final WorldbookSimulationResult? liveCheck;
  final Map<String, dynamic>? sessionBindingInfo;

  factory WorldbookDiagnosticReport.fromJson(Map<String, dynamic> json) {
    final sum = json['summary'] is Map
        ? Map<String, dynamic>.from(json['summary'] as Map)
        : const <String, dynamic>{};
    final rawIssues = json['issues'];
    final rawHeavy = json['topHeavyEntries'];
    final rawLive = json['liveCheck'];
    final rawBinding = json['sessionBindingInfo'];
    return WorldbookDiagnosticReport(
      worldbookId: (json['worldbookId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      score: (json['score'] as num?)?.toInt() ?? 100,
      status: (json['status'] ?? 'healthy').toString(),
      totalEntries: (sum['totalEntries'] as num?)?.toInt() ?? 0,
      enabledEntries: (sum['enabledEntries'] as num?)?.toInt() ?? 0,
      disabledEntries: (sum['disabledEntries'] as num?)?.toInt() ?? 0,
      staticCount: (sum['staticCount'] as num?)?.toInt() ?? 0,
      staticTokens: (sum['staticTokens'] as num?)?.toInt() ?? 0,
      dynamicCount: (sum['dynamicCount'] as num?)?.toInt() ?? 0,
      dynamicTokens: (sum['dynamicTokens'] as num?)?.toInt() ?? 0,
      totalTokens: (sum['totalTokens'] as num?)?.toInt() ?? 0,
      tokenBudget: (sum['tokenBudget'] as num?)?.toInt() ?? 16384,
      scanDepth: (sum['scanDepth'] as num?)?.toInt() ?? 8,
      bookLoadMode: (sum['bookLoadMode'] ?? 'hybrid').toString(),
      recursive: sum['recursive'] != false,
      maxSingleEntryTokens: (sum['maxSingleEntryTokens'] as num?)?.toInt() ?? 0,
      maxSingleEntryTitle: (sum['maxSingleEntryTitle'] ?? '').toString(),
      maxSingleEntryId: (sum['maxSingleEntryId'] ?? '').toString(),
      errorCount: (sum['errorCount'] as num?)?.toInt() ?? 0,
      warningCount: (sum['warningCount'] as num?)?.toInt() ?? 0,
      issues: rawIssues is List
          ? rawIssues
              .whereType<Map>()
              .map(
                (e) => WorldbookDiagnosticIssue.fromJson(
                  Map<String, dynamic>.from(e),
                ),
              )
              .toList()
          : const [],
      topHeavyEntries: rawHeavy is List
          ? rawHeavy
              .whereType<Map>()
              .map(
                (e) => WorldbookHeavyEntry.fromJson(
                  Map<String, dynamic>.from(e),
                ),
              )
              .toList()
          : const [],
      liveCheck: rawLive is Map
          ? WorldbookSimulationResult.fromJson(
              Map<String, dynamic>.from(rawLive),
            )
          : null,
      sessionBindingInfo: rawBinding is Map
          ? Map<String, dynamic>.from(rawBinding)
          : null,
    );
  }
}
