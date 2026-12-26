import 'package:flutter/foundation.dart';
import '../../../core/network/tavern_api_client.dart';

/// 角色立绘 / 背景媒体类型
enum PortraitMediaType {
  image, // 静态图片（PNG / JPG / 静态 WebP）
  animatedImage, // 循环动图（动态 WebP / GIF / APNG）
  video, // 静音循环视频（MP4 / WebM）
  live2d, // 真 Live2D Cubism 骨骼模型（.moc3 / .model3.json）
}

extension PortraitMediaTypeExt on PortraitMediaType {
  String get apiValue => switch (this) {
        PortraitMediaType.image => 'image',
        PortraitMediaType.animatedImage => 'animated_image',
        PortraitMediaType.video => 'video',
        PortraitMediaType.live2d => 'live2d',
      };

  bool get isDynamic => this != PortraitMediaType.image;

  String labelFor({String? format}) => switch (this) {
        PortraitMediaType.image => '静态立绘',
        PortraitMediaType.animatedImage => switch ((format ?? '').toLowerCase()) {
            'gif' => '循环 GIF',
            'webp' => '动态 WebP',
            'apng' => '动态 APNG',
            _ => '动态立绘',
          },
        PortraitMediaType.video => switch ((format ?? '').toLowerCase()) {
            'webm' => '循环 WebM',
            _ => '循环 MP4',
          },
        PortraitMediaType.live2d => 'Live2D',
      };

  static PortraitMediaType fromApiValue(String? raw, {String? fallbackUrl}) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'animated_image':
      case 'animated':
      case 'gif':
      case 'webp':
        return PortraitMediaType.animatedImage;
      case 'video':
      case 'mp4':
      case 'webm':
        return PortraitMediaType.video;
      case 'live2d':
      case 'moc3':
        return PortraitMediaType.live2d;
      case 'image':
        // 若显式声明 image 但 URL 明确为视频或 Live2D，以 URL 为准防止误渲染
        final inferred = inferFromUrl(fallbackUrl);
        if (inferred == PortraitMediaType.video ||
            inferred == PortraitMediaType.live2d) {
          return inferred;
        }
        return PortraitMediaType.image;
      default:
        return inferFromUrl(fallbackUrl);
    }
  }

  static PortraitMediaType inferFromUrl(String? rawUrl) {
    final clean = (rawUrl ?? '').trim();
    if (clean.isEmpty) return PortraitMediaType.image;
    final lower = clean.toLowerCase();
    if (lower.startsWith('data:image/gif') ||
        lower.startsWith('data:image/webp')) {
      return PortraitMediaType.animatedImage;
    }
    if (lower.startsWith('data:video/')) {
      return PortraitMediaType.video;
    }
    final pathOnly = lower.split('?').first.split('#').first;
    if (pathOnly.endsWith('.model3.json') || pathOnly.endsWith('.moc3')) {
      return PortraitMediaType.live2d;
    }
    if (pathOnly.endsWith('.mp4') ||
        pathOnly.endsWith('.webm') ||
        pathOnly.endsWith('.m4v')) {
      return PortraitMediaType.video;
    }
    if (pathOnly.endsWith('.gif') || pathOnly.endsWith('.webp')) {
      return PortraitMediaType.animatedImage;
    }
    return PortraitMediaType.image;
  }

  static String inferFormatFromUrl(String? rawUrl) {
    final pathOnly = (rawUrl ?? '').trim().toLowerCase().split('?').first;
    if (pathOnly.endsWith('.webp') || pathOnly.startsWith('data:image/webp')) {
      return 'webp';
    }
    if (pathOnly.endsWith('.gif') || pathOnly.startsWith('data:image/gif')) {
      return 'gif';
    }
    if (pathOnly.endsWith('.mp4') || pathOnly.endsWith('.m4v')) return 'mp4';
    if (pathOnly.endsWith('.webm')) return 'webm';
    if (pathOnly.endsWith('.model3.json') || pathOnly.endsWith('.moc3')) {
      return 'moc3';
    }
    if (pathOnly.endsWith('.png')) return 'png';
    if (pathOnly.endsWith('.jpg') || pathOnly.endsWith('.jpeg')) return 'jpg';
    return '';
  }
}

/// 将相对 `/uploads/...` 或 `/official-media/...` 地址拼接为可访问的完整 URL
String resolveTavernMediaUrl(String rawUrl) {
  final clean = rawUrl.trim();
  if (clean.isEmpty) return '';
  if (clean.startsWith('/uploads/') || clean.startsWith('/official-media/')) {
    return '${TavernApiClient.instance.baseUrl}$clean';
  }
  return clean;
}

/// 判断地址是否可直接交给 Flutter `Image` 组件渲染
bool isRenderableImageUrl(String? rawUrl) {
  final clean = (rawUrl ?? '').trim();
  if (clean.isEmpty) return false;
  final type = PortraitMediaTypeExt.inferFromUrl(clean);
  return type == PortraitMediaType.image ||
      type == PortraitMediaType.animatedImage;
}

/// 官方内置横竖双比例动态立绘常量（左侧/手机端自动竖版 9:16，桌面宽屏大背景自动联动真 2K 横版 16:9）
const String kOfficialStarlightPortraitVideo =
    '/official-media/starlight_oracle_portrait.mp4';
const String kOfficialStarlightPortraitMobileVideo =
    '/official-media/starlight_oracle_portrait_mobile.mp4';
const String kOfficialStarlightWideVideo =
    '/official-media/starlight_oracle_wide_2k.mp4';
const String kLegacyStarlightWideVideo =
    '/official-media/starlight_oracle_wide.mp4';
const String kOfficialStarlightPortraitPoster =
    'assets/portraits/starlight_oracle_portrait.jpg';
const String kOfficialStarlightWidePoster =
    'assets/wallpapers/starlight_oracle_wide_v3.jpg';
const String kLegacyStarlightWidePoster =
    'assets/wallpapers/starlight_oracle_wide.jpg';
const String kLegacyStarlightWidePosterV2 =
    'assets/wallpapers/starlight_oracle_wide_2k.jpg';

/// 官方男生旗舰「星穹幻喵 · 异瞳星魅」双比例媒体常量（竖版无损原片 MP4 + 桌面真 2K 16:9 横版星穹大背景）
const String kOfficialAstralNekoPortraitVideo =
    '/official-media/astral_neko_portrait.mp4';
const String kOfficialAstralNekoPortraitMobileVideo =
    '/official-media/astral_neko_portrait_mobile.mp4';
const String kOfficialAstralNekoPortraitPoster =
    'assets/portraits/astral_neko_portrait.jpg';
const String kOfficialAstralNekoWideWallpaper =
    'assets/wallpapers/astral_neko_wide_2k.jpg';

/// 官方女角色「星樱织梦 · 银发夜樱」双比例媒体常量（竖版无损裁剪 MP4 + 桌面 16:9 全画幅夜樱庭院横版 MP4）
const String kOfficialSakuraStarlightPortraitVideo =
    '/official-media/sakura_starlight_portrait.mp4';
const String kOfficialSakuraStarlightPortraitMobileVideo =
    '/official-media/sakura_starlight_portrait_mobile.mp4';
const String kOfficialSakuraStarlightWideVideo =
    '/official-media/sakura_starlight_wide.mp4';
const String kOfficialSakuraStarlightPortraitPoster =
    'assets/portraits/sakura_starlight_portrait.jpg';
const String kOfficialSakuraStarlightWidePoster =
    'assets/wallpapers/sakura_starlight_wide.jpg';

/// 官方女角色「绯月狐巫 · 雪夜神社」双比例媒体常量（720x1280 竖版 MP4 + 1280x720 16:9 横版 MP4 + 真 2K 静态封面）
const String kOfficialCrimsonKitsunePortraitVideo =
    '/official-media/crimson_kitsune_portrait.mp4';
const String kOfficialCrimsonKitsunePortraitMobileVideo =
    '/official-media/crimson_kitsune_portrait_mobile.mp4';
const String kOfficialCrimsonKitsuneWideVideo =
    '/official-media/crimson_kitsune_wide.mp4';
const String kOfficialCrimsonKitsunePortraitPoster =
    'assets/portraits/crimson_kitsune_portrait.jpg';
const String kOfficialCrimsonKitsuneWidePoster =
    'assets/wallpapers/crimson_kitsune_wide.jpg';

/// 官方男角色「苍渊龙君 · 星渊古殿」双比例媒体常量（720x1280 竖版 MP4 + 1280x720 16:9 横版 MP4 + 真 2K 静态封面）
const String kOfficialAbyssDragonPortraitVideo =
    '/official-media/abyss_dragon_portrait.mp4';
const String kOfficialAbyssDragonPortraitMobileVideo =
    '/official-media/abyss_dragon_portrait_mobile.mp4';
const String kOfficialAbyssDragonWideVideo =
    '/official-media/abyss_dragon_wide.mp4';
const String kOfficialAbyssDragonPortraitPoster =
    'assets/portraits/abyss_dragon_portrait.jpg';
const String kOfficialAbyssDragonWidePoster =
    'assets/wallpapers/abyss_dragon_wide.jpg';

bool _matchesMediaSuffix(String? rawUrl, String suffix) {
  final clean = (rawUrl ?? '').trim().split('?').first.split('#').first;
  if (clean.isEmpty) return false;
  return clean == suffix || clean.endsWith(suffix);
}

/// 若立绘属于官方双比例资源，自动推导其配对的桌面端真 2K 16:9 横版大背景地址
String? inferPairedWideMediaUrl(String? rawUrl) {
  if (_matchesMediaSuffix(rawUrl, kOfficialStarlightPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialStarlightPortraitMobileVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialStarlightPortraitPoster) ||
      _matchesMediaSuffix(rawUrl, kOfficialStarlightWidePoster) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWidePoster) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWidePosterV2)) {
    return kOfficialStarlightWideVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialAstralNekoPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAstralNekoPortraitMobileVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAstralNekoPortraitPoster) ||
      _matchesMediaSuffix(rawUrl, kOfficialAstralNekoWideWallpaper)) {
    return kOfficialAstralNekoWideWallpaper;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightPortraitMobileVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightPortraitPoster) ||
      _matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightWidePoster)) {
    return kOfficialSakuraStarlightWideVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsunePortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsunePortraitMobileVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsuneWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsunePortraitPoster) ||
      _matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsuneWidePoster)) {
    return kOfficialCrimsonKitsuneWideVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialAbyssDragonPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAbyssDragonPortraitMobileVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAbyssDragonWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAbyssDragonPortraitPoster) ||
      _matchesMediaSuffix(rawUrl, kOfficialAbyssDragonWidePoster)) {
    return kOfficialAbyssDragonWideVideo;
  }
  return null;
}

/// 若立绘属于官方双比例资源，自动推导其配对的真 2K 横版静态首帧封面
String? inferPairedWidePosterUrl(String? rawUrl) {
  final wide = inferPairedWideMediaUrl(rawUrl);
  if (wide == kOfficialStarlightWideVideo) {
    return kOfficialStarlightWidePoster;
  }
  if (wide == kOfficialAstralNekoWideWallpaper) {
    return kOfficialAstralNekoWideWallpaper;
  }
  if (wide == kOfficialSakuraStarlightWideVideo) {
    return kOfficialSakuraStarlightWidePoster;
  }
  if (wide == kOfficialCrimsonKitsuneWideVideo) {
    return kOfficialCrimsonKitsuneWidePoster;
  }
  if (wide == kOfficialAbyssDragonWideVideo) {
    return kOfficialAbyssDragonWidePoster;
  }
  return null;
}

/// 竖版立绘槽位防裁切纠偏：若误将官方横版背景填入竖版立绘槽位，自动映射为配对 9:16 正常竖版立绘
String? inferPairedPortraitMediaUrl(String? rawUrl) {
  if (_matchesMediaSuffix(rawUrl, kOfficialStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialStarlightWidePoster) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWidePoster) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWidePosterV2)) {
    return kOfficialStarlightPortraitVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialAstralNekoWideWallpaper)) {
    return kOfficialAstralNekoPortraitVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightWidePoster)) {
    return kOfficialSakuraStarlightPortraitVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsuneWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsuneWidePoster)) {
    return kOfficialCrimsonKitsunePortraitVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialAbyssDragonWideVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAbyssDragonWidePoster)) {
    return kOfficialAbyssDragonPortraitVideo;
  }
  return null;
}

/// 手机网页端轻流视频路由：将官方高清 MP4 自动切换为 ~2MB 540×960 轻流版，防止移动端解码 OOM（电脑与 App 保持原画质）
String resolveMobileWebVideoVariant(String rawUrl) {
  if (_matchesMediaSuffix(rawUrl, kOfficialStarlightPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialStarlightWideVideo) ||
      _matchesMediaSuffix(rawUrl, kLegacyStarlightWideVideo)) {
    return kOfficialStarlightPortraitMobileVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialAstralNekoPortraitVideo)) {
    return kOfficialAstralNekoPortraitMobileVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialSakuraStarlightWideVideo)) {
    return kOfficialSakuraStarlightPortraitMobileVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsunePortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialCrimsonKitsuneWideVideo)) {
    return kOfficialCrimsonKitsunePortraitMobileVideo;
  }
  if (_matchesMediaSuffix(rawUrl, kOfficialAbyssDragonPortraitVideo) ||
      _matchesMediaSuffix(rawUrl, kOfficialAbyssDragonWideVideo)) {
    return kOfficialAbyssDragonPortraitMobileVideo;
  }
  return rawUrl;
}

/// 动态立绘与 Live2D 元数据配置（支持双比例立绘配对：竖版立绘 + 桌面端 16:9 横版大背景）
@immutable
class PortraitMediaMeta {
  const PortraitMediaMeta({
    this.mediaUrl = '',
    this.posterUrl = '',
    this.wideMediaUrl = '',
    this.widePosterUrl = '',
    this.format = '',
    this.bundleId = '',
    this.modelJsonUrl = '',
    this.moc3Url = '',
    this.moc3Version = 0,
    this.moc3VersionLabel = '',
    this.motions = const [],
    this.expressions = const [],
    this.hitAreas = const [],
    this.hasPhysics = false,
    this.textureCount = 0,
    this.scale = 1.0,
    this.offsetX = 0.0,
    this.offsetY = 0.0,
    this.loop = true,
    this.muted = true,
    this.interactive = true,
    this.warnings = const [],
  });

  static const PortraitMediaMeta empty = PortraitMediaMeta();

  final String mediaUrl;
  final String posterUrl;
  /// 桌面端配对 16:9 横版大背景立绘地址（支持 MP4 / WebM / 动态 WebP / GIF / 高清图）
  final String wideMediaUrl;
  /// 桌面端横版大背景首帧静态封面（可选）
  final String widePosterUrl;
  final String format;
  final String bundleId;
  final String modelJsonUrl;
  final String moc3Url;
  final int moc3Version;
  final String moc3VersionLabel;
  final List<String> motions;
  final List<String> expressions;
  final List<String> hitAreas;
  final bool hasPhysics;
  final int textureCount;
  final double scale;
  final double offsetX;
  final double offsetY;
  final bool loop;
  final bool muted;
  final bool interactive;
  final List<String> warnings;

  bool get isEmpty =>
      mediaUrl.isEmpty &&
      posterUrl.isEmpty &&
      wideMediaUrl.isEmpty &&
      widePosterUrl.isEmpty &&
      modelJsonUrl.isEmpty &&
      bundleId.isEmpty;

  bool get hasExplicitWideMedia => wideMediaUrl.trim().isNotEmpty;

  factory PortraitMediaMeta.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return PortraitMediaMeta.empty;

    List<String> parseList(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }

    return PortraitMediaMeta(
      mediaUrl: (json['mediaUrl'] ?? '').toString().trim(),
      posterUrl: (json['posterUrl'] ?? '').toString().trim(),
      wideMediaUrl: (json['wideMediaUrl'] ?? '').toString().trim(),
      widePosterUrl: (json['widePosterUrl'] ?? '').toString().trim(),
      format: (json['format'] ?? '').toString().trim(),
      bundleId: (json['bundleId'] ?? '').toString().trim(),
      modelJsonUrl: (json['modelJsonUrl'] ?? '').toString().trim(),
      moc3Url: (json['moc3Url'] ?? '').toString().trim(),
      moc3Version: (json['moc3Version'] as num?)?.toInt() ?? 0,
      moc3VersionLabel: (json['moc3VersionLabel'] ?? '').toString().trim(),
      motions: parseList(json['motions']),
      expressions: parseList(json['expressions']),
      hitAreas: parseList(json['hitAreas']),
      hasPhysics: json['hasPhysics'] == true,
      textureCount: (json['textureCount'] as num?)?.toInt() ?? 0,
      scale: ((json['scale'] as num?)?.toDouble() ?? 1.0).clamp(0.3, 3.0),
      offsetX: ((json['offsetX'] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0),
      offsetY: ((json['offsetY'] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0),
      loop: json['loop'] != false,
      muted: json['muted'] != false,
      interactive: json['interactive'] != false,
      warnings: parseList(json['warnings']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (mediaUrl.isNotEmpty) 'mediaUrl': mediaUrl,
      if (posterUrl.isNotEmpty) 'posterUrl': posterUrl,
      if (wideMediaUrl.isNotEmpty) 'wideMediaUrl': wideMediaUrl,
      if (widePosterUrl.isNotEmpty) 'widePosterUrl': widePosterUrl,
      if (format.isNotEmpty) 'format': format,
      if (bundleId.isNotEmpty) 'bundleId': bundleId,
      if (modelJsonUrl.isNotEmpty) 'modelJsonUrl': modelJsonUrl,
      if (moc3Url.isNotEmpty) 'moc3Url': moc3Url,
      if (moc3Version > 0) 'moc3Version': moc3Version,
      if (moc3VersionLabel.isNotEmpty) 'moc3VersionLabel': moc3VersionLabel,
      if (motions.isNotEmpty) 'motions': motions,
      if (expressions.isNotEmpty) 'expressions': expressions,
      if (hitAreas.isNotEmpty) 'hitAreas': hitAreas,
      if (hasPhysics) 'hasPhysics': hasPhysics,
      if (textureCount > 0) 'textureCount': textureCount,
      'scale': scale,
      'offsetX': offsetX,
      'offsetY': offsetY,
      'loop': loop,
      'muted': muted,
      'interactive': interactive,
      if (warnings.isNotEmpty) 'warnings': warnings,
    };
  }

  PortraitMediaMeta copyWith({
    String? mediaUrl,
    String? posterUrl,
    String? wideMediaUrl,
    String? widePosterUrl,
    String? format,
    String? bundleId,
    String? modelJsonUrl,
    String? moc3Url,
    int? moc3Version,
    String? moc3VersionLabel,
    List<String>? motions,
    List<String>? expressions,
    List<String>? hitAreas,
    bool? hasPhysics,
    int? textureCount,
    double? scale,
    double? offsetX,
    double? offsetY,
    bool? loop,
    bool? muted,
    bool? interactive,
    List<String>? warnings,
  }) {
    return PortraitMediaMeta(
      mediaUrl: mediaUrl ?? this.mediaUrl,
      posterUrl: posterUrl ?? this.posterUrl,
      wideMediaUrl: wideMediaUrl ?? this.wideMediaUrl,
      widePosterUrl: widePosterUrl ?? this.widePosterUrl,
      format: format ?? this.format,
      bundleId: bundleId ?? this.bundleId,
      modelJsonUrl: modelJsonUrl ?? this.modelJsonUrl,
      moc3Url: moc3Url ?? this.moc3Url,
      moc3Version: moc3Version ?? this.moc3Version,
      moc3VersionLabel: moc3VersionLabel ?? this.moc3VersionLabel,
      motions: motions ?? this.motions,
      expressions: expressions ?? this.expressions,
      hitAreas: hitAreas ?? this.hitAreas,
      hasPhysics: hasPhysics ?? this.hasPhysics,
      textureCount: textureCount ?? this.textureCount,
      scale: scale ?? this.scale,
      offsetX: offsetX ?? this.offsetX,
      offsetY: offsetY ?? this.offsetY,
      loop: loop ?? this.loop,
      muted: muted ?? this.muted,
      interactive: interactive ?? this.interactive,
      warnings: warnings ?? this.warnings,
    );
  }

  /// 解析桌面端 16:9 横版大背景原始路径（支持自定义上传绑定与官方双比例自动配对）
  String? resolveWideMediaSource(String? fallbackPortraitUrl) {
    final explicit = wideMediaUrl.trim();
    if (explicit.isNotEmpty) return explicit;
    return inferPairedWideMediaUrl(mediaUrl) ??
        inferPairedWideMediaUrl(fallbackPortraitUrl);
  }

  /// 构造专供桌面宽屏大背景渲染使用的元数据
  PortraitMediaMeta? buildWideBackdropMeta(String? fallbackPortraitUrl) {
    final wideSrc = resolveWideMediaSource(fallbackPortraitUrl);
    if (wideSrc == null || wideSrc.isEmpty) return null;
    final poster = widePosterUrl.trim().isNotEmpty
        ? widePosterUrl.trim()
        : (inferPairedWidePosterUrl(wideSrc) ?? '');
    return PortraitMediaMeta(
      mediaUrl: wideSrc,
      posterUrl: poster,
      format: PortraitMediaTypeExt.inferFormatFromUrl(wideSrc),
      loop: true,
      muted: true,
      interactive: false,
    );
  }

  /// 竖版立绘槽位纠偏：确保左侧立绘框/手机端始终展示正常 9:16 竖版立绘
  String resolvePortraitSlotSource(String? fallbackPortraitUrl) {
    final raw = (fallbackPortraitUrl ?? '').trim().isNotEmpty
        ? fallbackPortraitUrl!.trim()
        : mediaUrl.trim();
    return inferPairedPortraitMediaUrl(raw) ?? raw;
  }

  /// 解析实际媒体播放地址（MP4 / WebP / GIF / .model3.json）
  String resolveMediaUrl(String? fallbackPortraitUrl) {
    final raw = modelJsonUrl.isNotEmpty
        ? modelJsonUrl
        : (mediaUrl.isNotEmpty ? mediaUrl : (fallbackPortraitUrl ?? ''));
    return resolveTavernMediaUrl(raw);
  }

  /// 解析用于静态封面与圆形头像的图片地址（避免把 MP4/.model3.json 传给 Image，同时确保更换静态图片立绘后优先使用新立绘）
  String? resolvePosterOrImageUrl(
    String? fallbackPortraitUrl,
    PortraitMediaType type,
  ) {
    if (type == PortraitMediaType.image) {
      final candidate = (fallbackPortraitUrl ?? '').trim().isNotEmpty
          ? fallbackPortraitUrl!.trim()
          : mediaUrl;
      if (isRenderableImageUrl(candidate)) {
        return resolveTavernMediaUrl(candidate);
      }
      if (mediaUrl.isNotEmpty && isRenderableImageUrl(mediaUrl)) {
        return resolveTavernMediaUrl(mediaUrl);
      }
    }
    if (posterUrl.isNotEmpty && isRenderableImageUrl(posterUrl)) {
      return resolveTavernMediaUrl(posterUrl);
    }
    if (type == PortraitMediaType.animatedImage) {
      final candidate = (fallbackPortraitUrl ?? '').trim().isNotEmpty
          ? fallbackPortraitUrl!.trim()
          : mediaUrl;
      if (isRenderableImageUrl(candidate)) {
        return resolveTavernMediaUrl(candidate);
      }
    }
    return null;
  }

  /// 构造后端 Live2D WebGL 舞台页地址
  String buildLive2dPlayerUrl(
    String? fallbackPortraitUrl, {
    required String playerId,
    bool? interactiveOverride,
  }) {
    final rawModel = modelJsonUrl.isNotEmpty
        ? modelJsonUrl
        : (mediaUrl.isNotEmpty ? mediaUrl : (fallbackPortraitUrl ?? ''));
    final cleanModel = rawModel.trim();
    if (cleanModel.isEmpty) return '';

    final base = TavernApiClient.instance.baseUrl;
    final query = <String, String>{
      'model': cleanModel.startsWith('/uploads/')
          ? cleanModel
          : resolveTavernMediaUrl(cleanModel),
      'scale': scale.toStringAsFixed(2),
      'offsetX': offsetX.toStringAsFixed(2),
      'offsetY': offsetY.toStringAsFixed(2),
      'interactive': (interactiveOverride ?? interactive) ? '1' : '0',
      'playerId': playerId,
      if (posterUrl.isNotEmpty)
        'poster': posterUrl.startsWith('/uploads/')
            ? posterUrl
            : resolveTavernMediaUrl(posterUrl),
    };
    return Uri.parse('$base/api/portraits/live2d/player')
        .replace(queryParameters: query)
        .toString();
  }
}

/// 上传或导入立绘的统一结果
@immutable
class PortraitImportResult {
  const PortraitImportResult({
    required this.portraitType,
    required this.portraitUrl,
    required this.portraitMeta,
  });

  final PortraitMediaType portraitType;
  final String portraitUrl;
  final PortraitMediaMeta portraitMeta;

  factory PortraitImportResult.fromApiJson(Map<String, dynamic> json) {
    final url = (json['portraitUrl'] ?? json['mediaUrl'] ?? json['modelJsonUrl'] ?? '')
        .toString()
        .trim();
    final meta = PortraitMediaMeta.fromJson(
      json['portraitMeta'] is Map<String, dynamic>
          ? json['portraitMeta'] as Map<String, dynamic>
          : null,
    );
    final type = PortraitMediaTypeExt.fromApiValue(
      json['portraitType']?.toString(),
      fallbackUrl: meta.modelJsonUrl.isNotEmpty ? meta.modelJsonUrl : url,
    );
    return PortraitImportResult(
      portraitType: type,
      portraitUrl: url,
      portraitMeta: meta,
    );
  }
}

/// Live2D 运行时事件回调载荷
@immutable
class Live2dStageStatus {
  const Live2dStageStatus({
    this.isReady = false,
    this.errorMessage,
    this.discoveredMotions = const [],
    this.discoveredExpressions = const [],
  });

  final bool isReady;
  final String? errorMessage;
  final List<String> discoveredMotions;
  final List<String> discoveredExpressions;
}

/// Live2D 前端交互控制器（统一桥接 Web iframe postMessage 与 Android WebView MethodChannel）
class TavernLive2dController extends ChangeNotifier {
  void Function(String group)? _onTriggerMotion;
  void Function(String name)? _onSetExpression;
  void Function(double scale, double offsetX, double offsetY)? _onSetTransform;
  void Function(bool interactive)? _onSetInteractive;

  Live2dStageStatus _status = const Live2dStageStatus();
  Live2dStageStatus get status => _status;

  void attach({
    required void Function(String group) onTriggerMotion,
    required void Function(String name) onSetExpression,
    required void Function(double scale, double offsetX, double offsetY)
        onSetTransform,
    required void Function(bool interactive) onSetInteractive,
  }) {
    _onTriggerMotion = onTriggerMotion;
    _onSetExpression = onSetExpression;
    _onSetTransform = onSetTransform;
    _onSetInteractive = onSetInteractive;
  }

  void detach() {
    _onTriggerMotion = null;
    _onSetExpression = null;
    _onSetTransform = null;
    _onSetInteractive = null;
  }

  void updateStageStatus(Live2dStageStatus next) {
    _status = next;
    notifyListeners();
  }

  void triggerMotion(String group) {
    _onTriggerMotion?.call(group);
  }

  void setExpression(String name) {
    _onSetExpression?.call(name);
  }

  void setTransform({
    required double scale,
    required double offsetX,
    required double offsetY,
  }) {
    _onSetTransform?.call(scale, offsetX, offsetY);
  }

  void setInteractive(bool interactive) {
    _onSetInteractive?.call(interactive);
  }
}
