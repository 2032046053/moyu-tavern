import 'package:flutter/material.dart';
import '../../../core/audio/character_tts_service.dart';
import 'portrait_media.dart';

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
    this.alternateGreetings = const <String>[],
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
    this.portraitType = PortraitMediaType.image,
    this.portraitMeta = PortraitMediaMeta.empty,
    this.voiceConfig = CharacterVoiceConfig.empty,
  });

  final String id;
  final String name;
  final String title;
  final String tagline;
  final List<String> tags;
  final String openingMessage;
  final List<String> alternateGreetings;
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
  final PortraitMediaType portraitType; // 立绘类型（静态 / 动态 WebP / GIF / MP4 / Live2D）
  final PortraitMediaMeta portraitMeta; // 立绘媒体与 Live2D 元数据
  final CharacterVoiceConfig voiceConfig; // 角色专属配音声线与演戏表演配置

  /// 实际生效的角色声线配置（若尚未手动指定声线原型，自动按人设/标签贴脸推断）
  CharacterVoiceConfig get effectiveVoiceConfig {
    if (voiceConfig.voicePresetId.trim().isNotEmpty) return voiceConfig;
    return voiceConfig.copyWith(
      voicePresetId: VoicePresetOption.inferPresetId(
        name: name,
        title: title,
        tags: tags,
        persona: systemPersona,
      ),
    );
  }

  /// 实际生效的立绘媒体类型（同时兼容仅填 URL 的场景）
  PortraitMediaType get effectivePortraitType {
    if (portraitType != PortraitMediaType.image) return portraitType;
    final candidate = portraitMeta.modelJsonUrl.isNotEmpty
        ? portraitMeta.modelJsonUrl
        : (portraitMeta.mediaUrl.isNotEmpty
            ? portraitMeta.mediaUrl
            : portraitAssetOrUrl);
    return PortraitMediaTypeExt.inferFromUrl(candidate);
  }

  /// 用于仅支持静态图片组件（如纯 Image 缩略图）的安全图片地址
  String? get avatarPortraitSource =>
      portraitMeta.resolvePosterOrImageUrl(portraitAssetOrUrl, effectivePortraitType);

  /// 用于圆形角色头像的真实立绘媒体地址（支持静态图、动态 WebP/GIF、循环 MP4/WebM 视频与 Live2D 裁切动态播放）
  String? get avatarMediaSource {
    final media = portraitMeta.resolveMediaUrl(portraitAssetOrUrl).trim();
    if (media.isNotEmpty) return media;
    return avatarPortraitSource;
  }

  /// 媒体类型角标文案（静态图片返回 null）
  String? get dynamicBadgeLabel {
    final type = effectivePortraitType;
    if (!type.isDynamic) return null;
    final fmt = portraitMeta.format.isNotEmpty
        ? portraitMeta.format
        : PortraitMediaTypeExt.inferFormatFromUrl(
            portraitMeta.resolveMediaUrl(portraitAssetOrUrl),
          );
    return type.labelFor(format: fmt);
  }

  /// 桌面端左侧竖版立绘舞台与手机端立绘使用的源（自动防止把官方 16:9 横版视频硬塞竖框）
  String? get verticalPortraitSource {
    final resolved = portraitMeta.resolvePortraitSlotSource(portraitAssetOrUrl);
    return resolved.isEmpty ? portraitAssetOrUrl : resolved;
  }

  /// 与 [verticalPortraitSource] 配套的竖版立绘元数据
  PortraitMediaMeta get verticalPortraitMeta {
    final vertical = verticalPortraitSource;
    if (vertical == null ||
        vertical.isEmpty ||
        vertical == portraitMeta.mediaUrl) {
      return portraitMeta;
    }
    if (vertical == kOfficialStarlightPortraitVideo &&
        portraitMeta.mediaUrl != kOfficialStarlightPortraitVideo) {
      return portraitMeta.copyWith(
        mediaUrl: kOfficialStarlightPortraitVideo,
        posterUrl: kOfficialStarlightPortraitPoster,
        wideMediaUrl: portraitMeta.wideMediaUrl.isNotEmpty
            ? portraitMeta.wideMediaUrl
            : kOfficialStarlightWideVideo,
        widePosterUrl: portraitMeta.widePosterUrl.isNotEmpty
            ? portraitMeta.widePosterUrl
            : kOfficialStarlightWidePoster,
      );
    }
    if (vertical == kOfficialSakuraStarlightPortraitVideo &&
        portraitMeta.mediaUrl != kOfficialSakuraStarlightPortraitVideo) {
      return portraitMeta.copyWith(
        mediaUrl: kOfficialSakuraStarlightPortraitVideo,
        posterUrl: kOfficialSakuraStarlightPortraitPoster,
        wideMediaUrl: portraitMeta.wideMediaUrl.isNotEmpty
            ? portraitMeta.wideMediaUrl
            : kOfficialSakuraStarlightWideVideo,
        widePosterUrl: portraitMeta.widePosterUrl.isNotEmpty
            ? portraitMeta.widePosterUrl
            : kOfficialSakuraStarlightWidePoster,
      );
    }
    if (vertical == kOfficialCrimsonKitsunePortraitVideo &&
        portraitMeta.mediaUrl != kOfficialCrimsonKitsunePortraitVideo) {
      return portraitMeta.copyWith(
        mediaUrl: kOfficialCrimsonKitsunePortraitVideo,
        posterUrl: kOfficialCrimsonKitsunePortraitPoster,
        wideMediaUrl: portraitMeta.wideMediaUrl.isNotEmpty
            ? portraitMeta.wideMediaUrl
            : kOfficialCrimsonKitsuneWideVideo,
        widePosterUrl: portraitMeta.widePosterUrl.isNotEmpty
            ? portraitMeta.widePosterUrl
            : kOfficialCrimsonKitsuneWidePoster,
      );
    }
    if (vertical == kOfficialAbyssDragonPortraitVideo &&
        portraitMeta.mediaUrl != kOfficialAbyssDragonPortraitVideo) {
      return portraitMeta.copyWith(
        mediaUrl: kOfficialAbyssDragonPortraitVideo,
        posterUrl: kOfficialAbyssDragonPortraitPoster,
        wideMediaUrl: portraitMeta.wideMediaUrl.isNotEmpty
            ? portraitMeta.wideMediaUrl
            : kOfficialAbyssDragonWideVideo,
        widePosterUrl: portraitMeta.widePosterUrl.isNotEmpty
            ? portraitMeta.widePosterUrl
            : kOfficialAbyssDragonWidePoster,
      );
    }
    return portraitMeta;
  }

  /// 桌面端配对 16:9 横版大背景立绘地址（支持玩家自定义双比例上传与官方双比例自动联动）
  String? get desktopWideBackdropSource =>
      portraitMeta.resolveWideMediaSource(portraitAssetOrUrl);

  /// 桌面端配对 16:9 横版大背景元数据
  PortraitMediaMeta? get desktopWideBackdropMeta =>
      portraitMeta.buildWideBackdropMeta(portraitAssetOrUrl);

  /// 当前角色是否具备「竖版立绘 + 桌面端 16:9 横版大背景」双比例联动配置
  bool get hasDualAspectPortrait =>
      (desktopWideBackdropSource ?? '').isNotEmpty;

  CharacterCardModel copyWith({
    String? id,
    String? name,
    String? title,
    String? tagline,
    List<String>? tags,
    String? openingMessage,
    List<String>? alternateGreetings,
    List<Color>? themeColors,
    Color? accentColor,
    int? lorebookCount,
    String? lastMessagePreview,
    String? lastActiveLabel,
    String? systemPersona,
    String? initialLocation,
    int? initialAffinity,
    bool? enableStatusBar,
    bool? isCustom,
    String? portraitAssetOrUrl,
    PortraitMediaType? portraitType,
    PortraitMediaMeta? portraitMeta,
    CharacterVoiceConfig? voiceConfig,
  }) {
    return CharacterCardModel(
      id: id ?? this.id,
      name: name ?? this.name,
      title: title ?? this.title,
      tagline: tagline ?? this.tagline,
      tags: tags ?? this.tags,
      openingMessage: openingMessage ?? this.openingMessage,
      alternateGreetings: alternateGreetings ?? this.alternateGreetings,
      themeColors: themeColors ?? this.themeColors,
      accentColor: accentColor ?? this.accentColor,
      lorebookCount: lorebookCount ?? this.lorebookCount,
      lastMessagePreview: lastMessagePreview ?? this.lastMessagePreview,
      lastActiveLabel: lastActiveLabel ?? this.lastActiveLabel,
      systemPersona: systemPersona ?? this.systemPersona,
      initialLocation: initialLocation ?? this.initialLocation,
      initialAffinity: initialAffinity ?? this.initialAffinity,
      enableStatusBar: enableStatusBar ?? this.enableStatusBar,
      isCustom: isCustom ?? this.isCustom,
      portraitAssetOrUrl: portraitAssetOrUrl ?? this.portraitAssetOrUrl,
      portraitType: portraitType ?? this.portraitType,
      portraitMeta: portraitMeta ?? this.portraitMeta,
      voiceConfig: voiceConfig ?? this.voiceConfig,
    );
  }
}
