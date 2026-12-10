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

/// 动态立绘与 Live2D 元数据配置
@immutable
class PortraitMediaMeta {
  const PortraitMediaMeta({
    this.mediaUrl = '',
    this.posterUrl = '',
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
      modelJsonUrl.isEmpty &&
      bundleId.isEmpty;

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

  /// 解析实际媒体播放地址（MP4 / WebP / GIF / .model3.json）
  String resolveMediaUrl(String? fallbackPortraitUrl) {
    final raw = modelJsonUrl.isNotEmpty
        ? modelJsonUrl
        : (mediaUrl.isNotEmpty ? mediaUrl : (fallbackPortraitUrl ?? ''));
    return resolveTavernMediaUrl(raw);
  }

  /// 解析用于静态封面与圆形头像的图片地址（避免把 MP4/.model3.json 传给 Image）
  String? resolvePosterOrImageUrl(
    String? fallbackPortraitUrl,
    PortraitMediaType type,
  ) {
    if (posterUrl.isNotEmpty && isRenderableImageUrl(posterUrl)) {
      return resolveTavernMediaUrl(posterUrl);
    }
    if (type == PortraitMediaType.image ||
        type == PortraitMediaType.animatedImage) {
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
