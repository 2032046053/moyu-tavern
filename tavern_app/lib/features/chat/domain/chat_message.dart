import 'package:flutter/foundation.dart';

/// 角色原生状态栏数据（替代粗糙 HTML 状态栏）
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

/// 聊天消息实体（支持树状多分支 Swipe + 流式状态）
@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.branches,
    this.activeBranchIndex = 0,
    this.isStreaming = false,
    this.statusData,
    required this.createdAt,
  });

  final String id;
  final MessageRole role;
  final List<String> branches;
  final int activeBranchIndex;
  final bool isStreaming;
  final CharacterStatusData? statusData;
  final DateTime createdAt;

  String get content =>
      branches.isEmpty ? '' : branches[activeBranchIndex.clamp(0, branches.length - 1)];

  int get branchCount => branches.length;

  ChatMessage copyWith({
    List<String>? branches,
    int? activeBranchIndex,
    bool? isStreaming,
    CharacterStatusData? statusData,
  }) {
    return ChatMessage(
      id: id,
      role: role,
      branches: branches ?? this.branches,
      activeBranchIndex: activeBranchIndex ?? this.activeBranchIndex,
      isStreaming: isStreaming ?? this.isStreaming,
      statusData: statusData ?? this.statusData,
      createdAt: createdAt,
    );
  }
}

/// 世界书条目（用于右侧会话抽屉快捷开关演示）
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
