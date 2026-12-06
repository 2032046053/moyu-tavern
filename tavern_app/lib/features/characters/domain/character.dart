import 'package:flutter/material.dart';

/// 角色卡领域模型（兼容后续后端 Character Card V2/V3 映射）
@immutable
class CharacterCardModel {
  const CharacterCardModel({
    required this.id,
    required this.name,
    required this.title,
    required this.tagline,
    required this.tags,
    required this.openingMessage,
    required this.themeColors,
    required this.accentColor,
    required this.lorebookCount,
    required this.lastMessagePreview,
    required this.lastActiveLabel,
    this.portraitAssetOrUrl,
  });

  final String id;
  final String name;
  final String title;
  final String tagline;
  final List<String> tags;
  final String openingMessage;
  final List<Color> themeColors; // 离线/立绘氛围渐变底色
  final Color accentColor;
  final int lorebookCount;
  final String lastMessagePreview;
  final String lastActiveLabel;
  final String? portraitAssetOrUrl; // 后续可接本地图片或后端立绘 URL
}
