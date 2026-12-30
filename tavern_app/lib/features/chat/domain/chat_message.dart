import 'package:flutter/foundation.dart';
import '../../image_gen/domain/image_gen_models.dart';
import '../../worldbook/domain/worldbook_package.dart';

/// 角色原生状态栏数据
@immutable
class CharacterStatusData {
  const CharacterStatusData({
    required this.timeText,
    required this.location,
    required this.mood,
    required this.affinity,
    required this.innerThought,
  });

  final String timeText;
  final String location;
  final String mood;
  final int affinity; // 0 ~ 100
  final String innerThought;
}

/// 消息角色类型
enum MessageRole { user, assistant }

/// 本轮对话实时命中的世界书词条摘要（Lorebook Hit Inspector）
@immutable
class WorldbookHitItem {
  const WorldbookHitItem({
    required this.title,
    this.bookTitle = '',
    this.zone = 'dynamic',
    this.matchedKeyword = '',
    this.triggerMode = '',
    this.recursionDepth = 0,
    this.triggeredBy = '',
    this.triggerSource = '',
    this.tokens = 0,
    this.excerpt = '',
  });

  final String title;
  final String bookTitle;
  final String zone; // static | dynamic
  final String matchedKeyword;
  final String triggerMode; // static | direct | recursion | agent
  final int recursionDepth;
  final String triggeredBy;
  final String triggerSource;
  final int tokens;
  final String excerpt;

  bool get isStatic => zone == 'static';

  factory WorldbookHitItem.fromJson(Map<String, dynamic> json) {
    return WorldbookHitItem(
      title: (json['title'] ?? '未命名设定').toString(),
      bookTitle: (json['bookTitle'] ?? '').toString(),
      zone: (json['zone'] ?? 'dynamic').toString(),
      matchedKeyword: (json['matchedKeyword'] ?? '').toString(),
      triggerMode: (json['triggerMode'] ?? '').toString(),
      recursionDepth: (json['recursionDepth'] as num?)?.toInt() ?? 0,
      triggeredBy: (json['triggeredBy'] ?? '').toString(),
      triggerSource: (json['triggerSource'] ?? '').toString(),
      tokens: (json['tokens'] as num?)?.toInt() ?? 0,
      excerpt: (json['excerpt'] ?? '').toString(),
    );
  }
}

/// 本轮对话触发的结构化剧情状态变更条目（Story State Diff Badge）
@immutable
class StoryStateDiffItem {
  const StoryStateDiffItem({
    required this.key,
    required this.label,
    required this.summary,
    this.before,
    this.after,
  });

  final String key;
  final String label;
  final String summary;
  final dynamic before;
  final dynamic after;

  factory StoryStateDiffItem.fromJson(Map<String, dynamic> json) {
    return StoryStateDiffItem(
      key: (json['key'] ?? '').toString(),
      label: (json['label'] ?? json['key'] ?? '状态').toString(),
      summary: (json['summary'] ?? '').toString(),
      before: json['before'],
      after: json['after'],
    );
  }
}


/// 本轮对话语义与滚动记忆召回摘要（Memory Recall Transparency）
@immutable
class MemoryHitItem {
  const MemoryHitItem({
    required this.source,
    required this.role,
    required this.excerpt,
    this.score,
  });

  final String source; // semantic | keyword | timeline | rolling_summary
  final String role; // user | assistant | system
  final String excerpt;
  final double? score;

  String get sourceLabel {
    switch (source) {
      case 'vault_hybrid':
        return '混合算法召回';
      case 'vault_classic':
        return '经典表格记忆';
      case 'vault_vector':
        return '向量语义召回';
      case 'vault_llm_logic':
        return 'LLM逻辑召回';
      case 'vault_crossfire':
        return '交火高精度召回';
      case 'semantic':
        return '语义召回';
      case 'keyword':
        return '关键词召回';
      case 'rolling_summary':
        return '滚动摘要';
      default:
        return '剧情时间线';
    }
  }

  factory MemoryHitItem.fromJson(Map<String, dynamic> json) {
    return MemoryHitItem(
      source: (json['source'] ?? 'timeline').toString(),
      role: (json['role'] ?? 'assistant').toString(),
      excerpt: (json['excerpt'] ?? '').toString(),
      score: (json['score'] as num?)?.toDouble(),
    );
  }
}

/// 请求前 Token 与费用区间预估结果
@immutable
class ChatCostEstimate {
  const ChatCostEstimate({
    required this.isMetered,
    required this.channelMode,
    required this.modelDisplayName,
    required this.label,
    required this.estimatedInputTokens,
    required this.estimatedMaxOutputTokens,
    required this.minCost,
    required this.maxCost,
    required this.reserveAmount,
    required this.walletBalance,
    required this.canAfford,
  });

  final bool isMetered;
  final String channelMode;
  final String modelDisplayName;
  final String label;
  final int estimatedInputTokens;
  final int estimatedMaxOutputTokens;
  final double minCost;
  final double maxCost;
  final double reserveAmount;
  final double walletBalance;
  final bool canAfford;

  factory ChatCostEstimate.fromJson(Map<String, dynamic> json) {
    return ChatCostEstimate(
      isMetered: json['isMetered'] == true,
      channelMode: (json['channelMode'] ?? 'custom').toString(),
      modelDisplayName: (json['modelDisplayName'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      estimatedInputTokens:
          (json['estimatedInputTokens'] as num?)?.toInt() ?? 0,
      estimatedMaxOutputTokens:
          (json['estimatedMaxOutputTokens'] as num?)?.toInt() ?? 0,
      minCost: (json['minCost'] as num?)?.toDouble() ?? 0.0,
      maxCost: (json['maxCost'] as num?)?.toDouble() ?? 0.0,
      reserveAmount: (json['reserveAmount'] as num?)?.toDouble() ?? 0.0,
      walletBalance: (json['walletBalance'] as num?)?.toDouble() ?? 0.0,
      canAfford: json['canAfford'] != false,
    );
  }
}

/// Ny八股去除器等第三方文风净化插件在单条回复上的单处修改明细
@immutable
class PluginCleanHitItem {
  const PluginCleanHitItem({
    required this.type,
    required this.ruleId,
    required this.ruleName,
    required this.before,
    required this.after,
  });

  final String type; // regex | syntax
  final String ruleId;
  final String ruleName;
  final String before;
  final String after;

  bool get isSyntax => type == 'syntax';

  factory PluginCleanHitItem.fromJson(Map<String, dynamic> json) {
    return PluginCleanHitItem(
      type: (json['type'] ?? 'regex').toString(),
      ruleId: (json['ruleId'] ?? '').toString(),
      ruleName: (json['ruleName'] ?? '去八股规则').toString(),
      before: (json['before'] ?? '').toString(),
      after: (json['after'] ?? '').toString(),
    );
  }
}

/// 单条 AI 回复附带的去八股净化报告与可还原底稿元数据
@immutable
class PluginCleanReport {
  const PluginCleanReport({
    required this.pluginId,
    required this.pluginName,
    this.mode = 'silent',
    this.keepOriginal = true,
    this.restored = false,
    this.totalHits = 0,
    this.regexHits = 0,
    this.syntaxHits = 0,
    this.originalText = '',
    this.cleanedText = '',
    this.hits = const <PluginCleanHitItem>[],
  });

  final String pluginId;
  final String pluginName;
  final String mode; // silent | review
  final bool keepOriginal;
  final bool restored;
  final int totalHits;
  final int regexHits;
  final int syntaxHits;
  final String originalText;
  final String cleanedText;
  final List<PluginCleanHitItem> hits;

  bool get hasDraft =>
      originalText.trim().isNotEmpty && cleanedText.trim().isNotEmpty;

  bool get isReviewPending => mode == 'review' && restored;

  bool get shouldShowBadge =>
      totalHits > 0 && (keepOriginal || mode == 'review');

  PluginCleanReport copyWith({
    bool? restored,
  }) {
    return PluginCleanReport(
      pluginId: pluginId,
      pluginName: pluginName,
      mode: mode,
      keepOriginal: keepOriginal,
      restored: restored ?? this.restored,
      totalHits: totalHits,
      regexHits: regexHits,
      syntaxHits: syntaxHits,
      originalText: originalText,
      cleanedText: cleanedText,
      hits: hits,
    );
  }

  factory PluginCleanReport.fromJson(Map<String, dynamic> json) {
    final rawHits = json['hits'];
    final parsedHits = rawHits is List
        ? rawHits
            .whereType<Map>()
            .map((e) => PluginCleanHitItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <PluginCleanHitItem>[];
    return PluginCleanReport(
      pluginId: (json['pluginId'] ?? '').toString(),
      pluginName: (json['pluginName'] ?? 'Ny八股去除器').toString(),
      mode: (json['mode'] ?? 'silent').toString(),
      keepOriginal: json['keepOriginal'] != false,
      restored: json['restored'] == true,
      totalHits: (json['totalHits'] as num?)?.toInt() ?? parsedHits.length,
      regexHits: (json['regexHits'] as num?)?.toInt() ?? 0,
      syntaxHits: (json['syntaxHits'] as num?)?.toInt() ?? 0,
      originalText: (json['originalText'] ?? '').toString(),
      cleanedText: (json['cleanedText'] ?? '').toString(),
      hits: parsedHits,
    );
  }
}

/// 聊天消息实体（支持多分支 Swipe、流式状态、世界书命中透视、剧情状态 diff、去八股底稿、群聊发言人归属与语音消息气泡）
@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.branches,
    this.activeBranchIndex = 0,
    this.isStreaming = false,
    this.isHidden = false,
    this.statusData,
    this.worldbookHits = const <WorldbookHitItem>[],
    this.memoryHits = const <MemoryHitItem>[],
    this.storyStateDiff = const <StoryStateDiffItem>[],
    this.illustrations = const <MessageIllustrationItem>[],
    this.inlineImagePrompt = '',
    this.pluginCleanReport,
    this.speakerCharacterId,
    this.speakerName,
    this.speakerAvatar,
    this.speakerAccentHex,
    this.voiceDurationSec,
    this.voiceFilePath,
    required this.createdAt,
  });

  final String id;
  final MessageRole role;
  final List<String> branches;
  final int activeBranchIndex;
  final bool isStreaming;
  final bool isHidden;
  final CharacterStatusData? statusData;
  final List<WorldbookHitItem> worldbookHits;
  final List<MemoryHitItem> memoryHits;
  final List<StoryStateDiffItem> storyStateDiff;
  final List<MessageIllustrationItem> illustrations;
  final String inlineImagePrompt;
  final PluginCleanReport? pluginCleanReport;
  final String? speakerCharacterId;
  final String? speakerName;
  final String? speakerAvatar;
  final String? speakerAccentHex;
  final int? voiceDurationSec; // 非空代表这是一条语音消息（秒）
  final String? voiceFilePath; // 真机录制的 .m4a 路径
  final DateTime createdAt;

  bool get isVoice => voiceDurationSec != null;

  String get content => branches.isEmpty
      ? ''
      : branches[activeBranchIndex.clamp(0, branches.length - 1)];

  /// 判断当前分支是否为后端/本地写入的纯报错占位消息（避免对异常提示渲染演绎台词/配图/心声等正文操作）
  bool get isErrorPlaceholder {
    if (role != MessageRole.assistant) return false;
    final trimmed = content.trim();
    if (trimmed.isEmpty) return false;
    return trimmed == '*生成异常*' ||
        trimmed.startsWith('*生成异常：') ||
        trimmed.startsWith('*生成异常:') ||
        trimmed.startsWith('生成异常：') ||
        trimmed.startsWith('生成异常:');
  }

  int get branchCount => branches.length;

  ChatMessage copyWith({
    List<String>? branches,
    int? activeBranchIndex,
    bool? isStreaming,
    bool? isHidden,
    CharacterStatusData? statusData,
    List<WorldbookHitItem>? worldbookHits,
    List<MemoryHitItem>? memoryHits,
    List<StoryStateDiffItem>? storyStateDiff,
    List<MessageIllustrationItem>? illustrations,
    String? inlineImagePrompt,
    PluginCleanReport? pluginCleanReport,
    String? speakerCharacterId,
    String? speakerName,
    String? speakerAvatar,
    String? speakerAccentHex,
  }) {
    return ChatMessage(
      id: id,
      role: role,
      branches: branches ?? this.branches,
      activeBranchIndex: activeBranchIndex ?? this.activeBranchIndex,
      isStreaming: isStreaming ?? this.isStreaming,
      isHidden: isHidden ?? this.isHidden,
      statusData: statusData ?? this.statusData,
      worldbookHits: worldbookHits ?? this.worldbookHits,
      memoryHits: memoryHits ?? this.memoryHits,
      storyStateDiff: storyStateDiff ?? this.storyStateDiff,
      illustrations: illustrations ?? this.illustrations,
      inlineImagePrompt: inlineImagePrompt ?? this.inlineImagePrompt,
      pluginCleanReport: pluginCleanReport ?? this.pluginCleanReport,
      speakerCharacterId: speakerCharacterId ?? this.speakerCharacterId,
      speakerName: speakerName ?? this.speakerName,
      speakerAvatar: speakerAvatar ?? this.speakerAvatar,
      speakerAccentHex: speakerAccentHex ?? this.speakerAccentHex,
      voiceDurationSec: voiceDurationSec,
      voiceFilePath: voiceFilePath,
      createdAt: createdAt,
    );
  }
}

/// 世界书条目（用于右侧会话抽屉快捷开关）
@immutable
class LorebookToggleItem {
  const LorebookToggleItem({
    required this.id,
    required this.title,
    required this.keywords,
    required this.enabled,
  });

  final String id;
  final String title;
  final String keywords;
  final bool enabled;

  LorebookToggleItem copyWith({bool? enabled}) {
    return LorebookToggleItem(
      id: id,
      title: title,
      keywords: keywords,
      enabled: enabled ?? this.enabled,
    );
  }
}

/// 绑定到当前角色会话的单本世界书配置（支持单角色绑定多本，独立指定静态常驻区 / 动态按需触发区）
@immutable
class BoundWorldbookItem {
  const BoundWorldbookItem({
    required this.worldbookId,
    required this.title,
    this.author = '',
    this.enabled = true,
    this.priority = 100,
    this.scanDepth = 8,
    this.tokenBudget = 16384,
    this.recursive = true,
    this.loadMode = WorldbookLoadMode.hybrid,
    this.totalEntries = 0,
    this.constantCount = 0,
    this.selectiveCount = 0,
    this.isPrivate = false,
  });

  final String worldbookId;
  final String title;
  final String author;
  final bool enabled;
  final int priority;
  final int scanDepth;
  final int tokenBudget;
  final bool recursive;
  final WorldbookLoadMode loadMode;
  final int totalEntries;
  final int constantCount;
  final int selectiveCount;
  final bool isPrivate;

  /// 当前 loadMode 下真正进入静态区（常驻）的词条数
  int get effectiveStaticCount {
    if (!enabled) return 0;
    switch (loadMode) {
      case WorldbookLoadMode.constant:
        return totalEntries;
      case WorldbookLoadMode.selective:
        return 0;
      case WorldbookLoadMode.hybrid:
        return constantCount;
    }
  }

  /// 当前 loadMode 下进入动态区（关键词按需触发）的词条数
  int get effectiveDynamicCount {
    if (!enabled) return 0;
    switch (loadMode) {
      case WorldbookLoadMode.constant:
        return 0;
      case WorldbookLoadMode.selective:
        return totalEntries;
      case WorldbookLoadMode.hybrid:
        return selectiveCount;
    }
  }

  BoundWorldbookItem copyWith({
    int? priority, int? scanDepth, int? tokenBudget, bool? recursive,
    bool? enabled,
    WorldbookLoadMode? loadMode,
  }) {
    return BoundWorldbookItem(
      worldbookId: worldbookId,
      title: title,
      author: author,
      priority: priority ?? this.priority, scanDepth: scanDepth ?? this.scanDepth,
      tokenBudget: tokenBudget ?? this.tokenBudget, recursive: recursive ?? this.recursive,
      enabled: enabled ?? this.enabled,
      loadMode: loadMode ?? this.loadMode,
      totalEntries: totalEntries,
      constantCount: constantCount,
      selectiveCount: selectiveCount,
      isPrivate: isPrivate,
    );
  }
}
