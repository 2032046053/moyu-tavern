import 'package:flutter/material.dart';
import '../../characters/domain/character.dart';

/// 世界书单条词条设定
@immutable
class WorldbookEntryModel {
  const WorldbookEntryModel({
    required this.id,
    required this.title,
    required this.keywords,
    required this.content,
    this.isConstant = false,
  });

  final String id;
  final String title;
  final String keywords; // 逗号分隔的触发关键词
  final String content; // 注入上下文的世界观/角色细节正文
  final bool isConstant; // 是否常驻生效
}

/// 世界书库中的完整「角色世界书」资源包（可供用户免费下载入库）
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
    this.bundledCharacter,
    this.isOfficial = true,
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
  final CharacterCardModel? bundledCharacter; // 可选配套新角色（下载世界书时可同步领入书架）
  final bool isOfficial;

  WorldbookPackageModel copyWith({
    int? downloadsCount,
  }) {
    return WorldbookPackageModel(
      id: id,
      title: title,
      author: author,
      summary: summary,
      coverAsset: coverAsset,
      accentColor: accentColor,
      tags: tags,
      entries: entries,
      downloadsCount: downloadsCount ?? this.downloadsCount,
      bundledCharacter: bundledCharacter,
      isOfficial: isOfficial,
    );
  }
}
