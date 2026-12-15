import 'package:flutter/foundation.dart';
import 'chat_message.dart';

/// ============================================================================
/// 1. 可视化上下文编译器与 Token 预算工作台模型
/// ============================================================================

@immutable
class ContextCompilerConfig {
  const ContextCompilerConfig({
    this.excludedBlockIds = const <String>[],
    this.lockedBlockIds = const <String>[],
    this.authorNote = '',
    this.authorNoteDepth = 2,
    this.budgetRatios = const <String, double>{
      'worldbook': 0.25,
      'memory': 0.15,
      'history': 0.55,
    },
  });

  final List<String> excludedBlockIds;
  final List<String> lockedBlockIds;
  final String authorNote;
  final int authorNoteDepth;
  final Map<String, double> budgetRatios;

  factory ContextCompilerConfig.fromJson(Map<String, dynamic> json) {
    final excluded = (json['excludedBlockIds'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    final locked = (json['lockedBlockIds'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    final rawRatios = json['budgetRatios'];
    final ratios = <String, double>{
      'worldbook': 0.25,
      'memory': 0.15,
      'history': 0.55,
    };
    if (rawRatios is Map) {
      for (final entry in rawRatios.entries) {
        final v = (entry.value as num?)?.toDouble();
        if (v != null && v.isFinite) {
          ratios[entry.key.toString()] = v;
        }
      }
    }
    return ContextCompilerConfig(
      excludedBlockIds: excluded,
      lockedBlockIds: locked,
      authorNote: (json['authorNote'] ?? '').toString(),
      authorNoteDepth: (json['authorNoteDepth'] as num?)?.toInt() ?? 2,
      budgetRatios: ratios,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'excludedBlockIds': excludedBlockIds,
        'lockedBlockIds': lockedBlockIds,
        'authorNote': authorNote,
        'authorNoteDepth': authorNoteDepth,
        'budgetRatios': budgetRatios,
      };
}

@immutable
class CompiledPromptBlock {
  const CompiledPromptBlock({
    required this.blockId,
    required this.sourceType,
    required this.title,
    required this.role,
    required this.tokenCount,
    required this.priority,
    required this.locked,
    required this.excluded,
    required this.truncated,
    this.droppedReason = '',
    this.canExclude = true,
    this.canLock = true,
    this.preview = '',
  });

  final String blockId;
  final String sourceType;
  final String title;
  final String role;
  final int tokenCount;
  final int priority;
  final bool locked;
  final bool excluded;
  final bool truncated;
  final String droppedReason;
  final bool canExclude;
  final bool canLock;
  final String preview;

  factory CompiledPromptBlock.fromJson(Map<String, dynamic> json) {
    return CompiledPromptBlock(
      blockId: (json['blockId'] ?? '').toString(),
      sourceType: (json['sourceType'] ?? 'preset').toString(),
      title: (json['title'] ?? '未命名区块').toString(),
      role: (json['role'] ?? 'system').toString(),
      tokenCount: (json['tokenCount'] as num?)?.toInt() ?? 0,
      priority: (json['priority'] as num?)?.toInt() ?? 50,
      locked: json['locked'] == true,
      excluded: json['excluded'] == true,
      truncated: json['truncated'] == true,
      droppedReason: (json['droppedReason'] ?? '').toString(),
      canExclude: json['canExclude'] != false,
      canLock: json['canLock'] != false,
      preview: (json['preview'] ?? '').toString(),
    );
  }
}

@immutable
class CompiledPromptAst {
  const CompiledPromptAst({
    required this.targetLimitTokens,
    required this.usedTokens,
    required this.excludedTokens,
    required this.droppedTokens,
    required this.utilization,
    required this.categoryBreakdown,
    required this.blocks,
    required this.config,
  });

  final int targetLimitTokens;
  final int usedTokens;
  final int excludedTokens;
  final int droppedTokens;
  final double utilization;
  final Map<String, int> categoryBreakdown;
  final List<CompiledPromptBlock> blocks;
  final ContextCompilerConfig config;

  factory CompiledPromptAst.fromJson(Map<String, dynamic> json) {
    final rawBreakdown = json['categoryBreakdown'];
    final breakdown = <String, int>{};
    if (rawBreakdown is Map) {
      for (final e in rawBreakdown.entries) {
        breakdown[e.key.toString()] = (e.value as num?)?.toInt() ?? 0;
      }
    }
    final rawBlocks = json['blocks'];
    final blocks = rawBlocks is List
        ? rawBlocks
            .whereType<Map>()
            .map(
              (m) => CompiledPromptBlock.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList()
        : const <CompiledPromptBlock>[];
    final rawCfg = json['config'];
    return CompiledPromptAst(
      targetLimitTokens:
          (json['targetLimitTokens'] as num?)?.toInt() ?? 131072,
      usedTokens: (json['usedTokens'] as num?)?.toInt() ?? 0,
      excludedTokens: (json['excludedTokens'] as num?)?.toInt() ?? 0,
      droppedTokens: (json['droppedTokens'] as num?)?.toInt() ?? 0,
      utilization: (json['utilization'] as num?)?.toDouble() ?? 0.0,
      categoryBreakdown: breakdown,
      blocks: blocks,
      config: rawCfg is Map
          ? ContextCompilerConfig.fromJson(Map<String, dynamic>.from(rawCfg))
          : const ContextCompilerConfig(),
    );
  }
}

/// ============================================================================
/// 2. 结构化剧情状态与关系变量引擎模型
/// ============================================================================

@immutable
class StoryStateHistoryEntry {
  const StoryStateHistoryEntry({
    required this.version,
    required this.timestamp,
    required this.source,
    this.messageId = '',
    this.note = '',
    this.diff = const <StoryStateDiffItem>[],
  });

  final int version;
  final String timestamp;
  final String source; // ai | user | rollback
  final String messageId;
  final String note;
  final List<StoryStateDiffItem> diff;

  factory StoryStateHistoryEntry.fromJson(Map<String, dynamic> json) {
    final rawDiff = json['diff'];
    return StoryStateHistoryEntry(
      version: (json['version'] as num?)?.toInt() ?? 1,
      timestamp: (json['timestamp'] ?? '').toString(),
      source: (json['source'] ?? 'ai').toString(),
      messageId: (json['messageId'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      diff: rawDiff is List
          ? rawDiff
              .whereType<Map>()
              .map(
                (e) => StoryStateDiffItem.fromJson(
                  Map<String, dynamic>.from(e),
                ),
              )
              .toList()
          : const <StoryStateDiffItem>[],
    );
  }
}

@immutable
class StoryStateModel {
  const StoryStateModel({
    this.enabled = true,
    this.autoExtract = true,
    this.version = 1,
    this.affinity = 60,
    this.trust = 50,
    this.stamina = 100,
    this.gold = 100,
    this.location = '酒馆内室',
    this.timeOfDay = '初夜',
    this.relationshipStage = '初遇',
    this.condition = '正常',
    this.inventory = const <String>[],
    this.activeQuests = const <String>[],
    this.custom = const <String, String>{},
    this.history = const <StoryStateHistoryEntry>[],
  });

  final bool enabled;
  final bool autoExtract;
  final int version;
  final int affinity;
  final int trust;
  final int stamina;
  final int gold;
  final String location;
  final String timeOfDay;
  final String relationshipStage;
  final String condition;
  final List<String> inventory;
  final List<String> activeQuests;
  final Map<String, String> custom;
  final List<StoryStateHistoryEntry> history;

  factory StoryStateModel.fromJson(Map<String, dynamic> json) {
    final vars = json['variables'] is Map
        ? Map<String, dynamic>.from(json['variables'] as Map)
        : const <String, dynamic>{};
    final rawCustom = vars['custom'];
    final customMap = <String, String>{};
    if (rawCustom is Map) {
      for (final e in rawCustom.entries) {
        final k = e.key.toString().trim();
        final v = e.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) customMap[k] = v;
      }
    }
    final rawHist = json['history'];
    return StoryStateModel(
      enabled: json['enabled'] != false,
      autoExtract: json['autoExtract'] != false,
      version: (json['version'] as num?)?.toInt() ?? 1,
      affinity: (vars['affinity'] as num?)?.toInt() ?? 60,
      trust: (vars['trust'] as num?)?.toInt() ?? 50,
      stamina: (vars['stamina'] as num?)?.toInt() ?? 100,
      gold: (vars['gold'] as num?)?.toInt() ?? 100,
      location: (vars['location'] ?? '酒馆内室').toString(),
      timeOfDay: (vars['timeOfDay'] ?? '初夜').toString(),
      relationshipStage: (vars['relationshipStage'] ?? '初遇').toString(),
      condition: (vars['condition'] ?? '正常').toString(),
      inventory: (vars['inventory'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList() ??
          const <String>[],
      activeQuests: (vars['activeQuests'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList() ??
          const <String>[],
      custom: customMap,
      history: rawHist is List
          ? rawHist
              .whereType<Map>()
              .map(
                (e) => StoryStateHistoryEntry.fromJson(
                  Map<String, dynamic>.from(e),
                ),
              )
              .toList()
          : const <StoryStateHistoryEntry>[],
    );
  }
}

/// ============================================================================
/// 3. 节点级分支树与世界线并排对比模型
/// ============================================================================

@immutable
class WorldlineNodeModel {
  const WorldlineNodeModel({
    required this.id,
    required this.name,
    this.tag = '',
    this.summary = '',
    this.parentWorldlineId,
    this.forkFromMessageId,
    this.forkFromSeq = 0,
    this.messageCount = 0,
    this.depth = 0,
    this.isActive = false,
    this.colorHex = '#FB7299',
    this.createdAt = '',
    this.childrenIds = const <String>[],
  });

  final String id;
  final String name;
  final String tag;
  final String summary;
  final String? parentWorldlineId;
  final String? forkFromMessageId;
  final int forkFromSeq;
  final int messageCount;
  final int depth;
  final bool isActive;
  final String colorHex;
  final String createdAt;
  final List<String> childrenIds;

  factory WorldlineNodeModel.fromJson(Map<String, dynamic> json) {
    return WorldlineNodeModel(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '未命名世界线').toString(),
      tag: (json['tag'] ?? '').toString(),
      summary: (json['summary'] ?? '').toString(),
      parentWorldlineId: json['parentWorldlineId']?.toString(),
      forkFromMessageId: json['forkFromMessageId']?.toString(),
      forkFromSeq: (json['forkFromSeq'] as num?)?.toInt() ?? 0,
      messageCount: (json['messageCount'] as num?)?.toInt() ?? 0,
      depth: (json['depth'] as num?)?.toInt() ?? 0,
      isActive: json['isActive'] == true,
      colorHex: (json['colorHex'] ?? '#FB7299').toString(),
      createdAt: (json['createdAt'] ?? '').toString(),
      childrenIds: (json['childrenIds'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[],
    );
  }
}

@immutable
class WorldlineDiffRow {
  const WorldlineDiffRow({
    required this.seq,
    required this.status,
    this.leftRole,
    this.leftContent,
    this.leftMessageId,
    this.rightRole,
    this.rightContent,
    this.rightMessageId,
  });

  final int seq;
  final String status; // same | changed | left_only | right_only
  final String? leftRole;
  final String? leftContent;
  final String? leftMessageId;
  final String? rightRole;
  final String? rightContent;
  final String? rightMessageId;

  factory WorldlineDiffRow.fromJson(Map<String, dynamic> json) {
    final left = json['left'] is Map
        ? Map<String, dynamic>.from(json['left'] as Map)
        : null;
    final right = json['right'] is Map
        ? Map<String, dynamic>.from(json['right'] as Map)
        : null;
    return WorldlineDiffRow(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      status: (json['status'] ?? 'same').toString(),
      leftRole: left?['role']?.toString(),
      leftContent: left?['content']?.toString(),
      leftMessageId: left?['id']?.toString(),
      rightRole: right?['role']?.toString(),
      rightContent: right?['content']?.toString(),
      rightMessageId: right?['id']?.toString(),
    );
  }
}

@immutable
class WorldlineDiffResult {
  const WorldlineDiffResult({
    required this.leftName,
    required this.rightName,
    required this.forkSeq,
    required this.commonPrefixCount,
    required this.divergenceCount,
    required this.rows,
  });

  final String leftName;
  final String rightName;
  final int forkSeq;
  final int commonPrefixCount;
  final int divergenceCount;
  final List<WorldlineDiffRow> rows;

  factory WorldlineDiffResult.fromJson(Map<String, dynamic> json) {
    final rawRows = json['rows'];
    return WorldlineDiffResult(
      leftName: (json['leftName'] ?? '左侧世界线').toString(),
      rightName: (json['rightName'] ?? '右侧世界线').toString(),
      forkSeq: (json['forkSeq'] as num?)?.toInt() ?? 0,
      commonPrefixCount: (json['commonPrefixCount'] as num?)?.toInt() ?? 0,
      divergenceCount: (json['divergenceCount'] as num?)?.toInt() ?? 0,
      rows: rawRows is List
          ? rawRows
              .whereType<Map>()
              .map(
                (e) => WorldlineDiffRow.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : const <WorldlineDiffRow>[],
    );
  }
}

/// ============================================================================
/// 4. 多角色群聊与导演轮流发言模型
/// ============================================================================

enum GroupTurnPolicy {
  contextual('contextual', '情境智选', '按对话内容自动挑选最契合的角色接话'),
  sequential('sequential', '顺位轮询', '按席位顺序依次轮流发言'),
  manual('manual', '点名发言', '优先由你 @点名 指定的角色回应'),
  allReply('all_reply', '全员依次回应', '未静音的在场角色按序逐一发表反应');

  const GroupTurnPolicy(this.apiValue, this.label, this.description);

  final String apiValue;
  final String label;
  final String description;

  static GroupTurnPolicy fromApi(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'sequential':
        return GroupTurnPolicy.sequential;
      case 'manual':
        return GroupTurnPolicy.manual;
      case 'all_reply':
        return GroupTurnPolicy.allReply;
      default:
        return GroupTurnPolicy.contextual;
    }
  }
}

@immutable
class GroupMemberInfo {
  const GroupMemberInfo({
    required this.id,
    required this.name,
    this.title = '',
    this.portraitUrl = '',
    this.accentHex = '#FB7299',
    this.isPrimary = false,
    this.isMuted = false,
  });

  final String id;
  final String name;
  final String title;
  final String portraitUrl;
  final String accentHex;
  final bool isPrimary;
  final bool isMuted;

  factory GroupMemberInfo.fromJson(Map<String, dynamic> json) {
    return GroupMemberInfo(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '旅伴').toString(),
      title: (json['title'] ?? '').toString(),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      accentHex: (json['accentHex'] ?? '#FB7299').toString(),
      isPrimary: json['isPrimary'] == true,
      isMuted: json['isMuted'] == true,
    );
  }
}

@immutable
class GroupTheaterConfig {
  const GroupTheaterConfig({
    this.enabled = false,
    this.turnPolicy = GroupTurnPolicy.contextual,
    this.members = const <GroupMemberInfo>[],
    this.mutedCharacterIds = const <String>[],
  });

  final bool enabled;
  final GroupTurnPolicy turnPolicy;
  final List<GroupMemberInfo> members;
  final List<String> mutedCharacterIds;

  bool get isGroupActive => enabled && members.length > 1;

  factory GroupTheaterConfig.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['members'];
    final members = rawMembers is List
        ? rawMembers
            .whereType<Map>()
            .map((e) => GroupMemberInfo.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <GroupMemberInfo>[];
    final muted = (json['mutedCharacterIds'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    return GroupTheaterConfig(
      enabled: json['enabled'] == true,
      turnPolicy: GroupTurnPolicy.fromApi(json['turnPolicy']?.toString()),
      members: members,
      mutedCharacterIds: muted,
    );
  }
}
