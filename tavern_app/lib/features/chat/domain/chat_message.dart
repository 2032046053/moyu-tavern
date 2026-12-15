import 'package:flutter/foundation.dart';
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
    this.tokens = 0,
    this.excerpt = '',
  });

  final String title;
  final String bookTitle;
  final String zone; // static | dynamic
  final String matchedKeyword;
  final int tokens;
  final String excerpt;

  bool get isStatic => zone == 'static';

  factory WorldbookHitItem.fromJson(Map<String, dynamic> json) {
    return WorldbookHitItem(
      title: (json['title'] ?? '未命名设定').toString(),
      bookTitle: (json['bookTitle'] ?? '').toString(),
      zone: (json['zone'] ?? 'dynamic').toString(),
      matchedKeyword: (json['matchedKeyword'] ?? '').toString(),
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

/// 聊天消息实体（支持多分支 Swipe、流式状态、世界书命中透视、剧情状态 diff、群聊发言人归属与语音消息气泡）
@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.branches,
    this.activeBranchIndex = 0,
    this.isStreaming = false,
    this.statusData,
    this.worldbookHits = const <WorldbookHitItem>[],
    this.storyStateDiff = const <StoryStateDiffItem>[],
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
  final CharacterStatusData? statusData;
  final List<WorldbookHitItem> worldbookHits;
  final List<StoryStateDiffItem> storyStateDiff;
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

  int get branchCount => branches.length;

  ChatMessage copyWith({
    List<String>? branches,
    int? activeBranchIndex,
    bool? isStreaming,
    CharacterStatusData? statusData,
    List<WorldbookHitItem>? worldbookHits,
    List<StoryStateDiffItem>? storyStateDiff,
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
      statusData: statusData ?? this.statusData,
      worldbookHits: worldbookHits ?? this.worldbookHits,
      storyStateDiff: storyStateDiff ?? this.storyStateDiff,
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
    this.tokenBudget = 2048,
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
