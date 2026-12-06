import 'package:flutter/material.dart';

/// 预置二次元立绘氛围色盘（供自定义创建酒馆时一键选用）
@immutable
class TavernColorPalette {
  const TavernColorPalette({
    required this.id,
    required this.name,
    required this.accentColor,
    required this.gradientColors,
  });

  final String id;
  final String name;
  final Color accentColor;
  final List<Color> gradientColors;

  static const List<TavernColorPalette> presets = [
    TavernColorPalette(
      id: 'starlight_violet',
      name: '星渊幻紫',
      accentColor: Color(0xFFB39DFF),
      gradientColors: [Color(0xFF1F163D), Color(0xFF392363), Color(0xFF12182D)],
    ),
    TavernColorPalette(
      id: 'neon_sakura',
      name: '霓虹樱粉',
      accentColor: Color(0xFFFF7EB6),
      gradientColors: [Color(0xFF111C2F), Color(0xFF2B1C3D), Color(0xFF0A121F)],
    ),
    TavernColorPalette(
      id: 'amber_tea',
      name: '琥珀暖茶',
      accentColor: Color(0xFFF3B57A),
      gradientColors: [Color(0xFF2B1E19), Color(0xFF4A2E25), Color(0xFF181210)],
    ),
    TavernColorPalette(
      id: 'azure_abyss',
      name: '深海琉璃',
      accentColor: Color(0xFF6EC8FF),
      gradientColors: [Color(0xFF0F2033), Color(0xFF183B56), Color(0xFF0A1422)],
    ),
    TavernColorPalette(
      id: 'crimson_moon',
      name: '绯红月夜',
      accentColor: Color(0xFFFF6E7F),
      gradientColors: [Color(0xFF2B111A), Color(0xFF471828), Color(0xFF160B10)],
    ),
    TavernColorPalette(
      id: 'emerald_mist',
      name: '森语翡翠',
      accentColor: Color(0xFF6EE7B7),
      gradientColors: [Color(0xFF0F2622), Color(0xFF194038), Color(0xFF0B1816)],
    ),
  ];
}

/// 角色与专属酒馆领域模型（兼容后续后端 Character Card V2/V3 映射）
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
    this.systemPersona = '',
    this.initialLocation = '酒馆内室',
    this.initialAffinity = 60,
    this.enableStatusBar = true,
    this.isCustom = false,
    this.portraitAssetOrUrl,
  });

  final String id;
  final String name;
  final String title;
  final String tagline;
  final List<String> tags;
  final String openingMessage;
  final List<Color> themeColors;
  final Color accentColor;
  final int lorebookCount;
  final String lastMessagePreview;
  final String lastActiveLabel;
  final String systemPersona; // 角色人设与酒馆世界背景
  final String initialLocation; // 初始场景地点
  final int initialAffinity; // 初始好感度 (0~100)
  final bool enableStatusBar; // 是否启用原生状态栏卡片
  final bool isCustom; // 是否为用户自建酒馆
  final String? portraitAssetOrUrl;
}
