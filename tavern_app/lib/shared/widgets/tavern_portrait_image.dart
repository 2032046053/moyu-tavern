import 'dart:collection';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/layout/tavern_responsive.dart';
import '../../core/network/tavern_api_client.dart';
import '../../core/platform/desktop_window_helper.dart';
import '../../core/platform/web_env_helper.dart';
import '../../core/portrait_cache.dart';
import '../../core/theme/tavern_theme.dart';
import '../../features/characters/domain/portrait_media.dart';
import 'dynamic_portrait_platform.dart';

// 字节预算 Base64 Data-URI LRU 缓存（单图 <= 8MB，总字节 <= 48MB，最多 24 条，拒绝超长 >12MB 字符串）
const int _maxDecodedDataUriBytes = 8 * 1024 * 1024;
const int _decodedDataUriBudgetBytes = 48 * 1024 * 1024;
const int _maxDataUriChars = 12 * 1024 * 1024;
const int _maxDecodedDataUriEntries = 24;

final LinkedHashMap<String, Uint8List> _decodedDataUriCache =
    LinkedHashMap<String, Uint8List>();
int _decodedDataUriCacheBytes = 0;

void _trimDecodedDataUriCache() {
  while ((_decodedDataUriCacheBytes > _decodedDataUriBudgetBytes ||
          _decodedDataUriCache.length > _maxDecodedDataUriEntries) &&
      _decodedDataUriCache.isNotEmpty) {
    final oldestKey = _decodedDataUriCache.keys.first;
    final removed = _decodedDataUriCache.remove(oldestKey);
    if (removed != null) {
      _decodedDataUriCacheBytes -= removed.length;
    }
  }
  if (_decodedDataUriCacheBytes < 0) {
    _decodedDataUriCacheBytes = 0;
  }
}

Uint8List? _decodeDataUriCached(String dataUri) {
  if (dataUri.length > _maxDataUriChars) return null;
  final cached = _decodedDataUriCache.remove(dataUri);
  if (cached != null) {
    _decodedDataUriCache[dataUri] = cached;
    return cached;
  }
  final commaIdx = dataUri.indexOf(',');
  if (commaIdx == -1) return null;
  try {
    final bytes = base64Decode(dataUri.substring(commaIdx + 1));
    if (bytes.length > _maxDecodedDataUriBytes) return null;
    _decodedDataUriCache[dataUri] = bytes;
    _decodedDataUriCacheBytes += bytes.length;
    _trimDecodedDataUriCache();
    return bytes;
  } catch (_) {
    return null;
  }
}

@visibleForTesting
Uint8List? decodeDataUriForTest(String dataUri) => _decodeDataUriCached(dataUri);

@visibleForTesting
void clearDecodedDataUriCacheForTest() {
  _decodedDataUriCache.clear();
  _decodedDataUriCacheBytes = 0;
}

@visibleForTesting
int decodedDataUriCacheBytesForTest() => _decodedDataUriCacheBytes;

@visibleForTesting
int decodedDataUriCacheCountForTest() => _decodedDataUriCache.length;

/// 大厅网格动态 MP4 立绘全局并发配额协调器（防止滑过卡片或 Web 网格同时拉起多路硬件解码器）
class PortraitVideoQuota {
  PortraitVideoQuota._();

  static final PortraitVideoQuota instance = PortraitVideoQuota._();

  int _activeCount = 0;
  int _maxConcurrent = 1;

  int get activeCount => _activeCount;
  int get maxConcurrent => _maxConcurrent;

  bool acquire() {
    if (_activeCount >= _maxConcurrent) return false;
    _activeCount++;
    return true;
  }

  void release() {
    if (_activeCount > 0) {
      _activeCount--;
    }
  }

  @visibleForTesting
  void resetForTest({int maxConcurrent = 1}) {
    _activeCount = 0;
    _maxConcurrent = maxConcurrent < 1 ? 1 : maxConcurrent;
  }
}

/// 判断图片路径是否可能包含多帧动画（动态 WebP / GIF / APNG 绝不做 ResizeImage 降采样，防止丢失动画帧）
bool _mayBeAnimatedImage(String path) {
  final lower = path.toLowerCase();
  if (lower.startsWith('data:image/gif') ||
      lower.startsWith('data:image/webp')) {
    return true;
  }
  final clean = lower.split('?').first.split('#').first;
  return clean.endsWith('.gif') ||
      clean.endsWith('.webp') ||
      clean.endsWith('.apng');
}

Widget _buildFlexibleImage({
  required String path,
  required BoxFit fit,
  Alignment alignment = Alignment.center,
  double? width,
  double? height,
  int? cacheWidth,
  Animation<double>? opacity,
  required Widget fallback,
}) {
  if (!isRenderableImageUrl(path)) {
    return fallback;
  }

  final safeCacheWidth =
      (cacheWidth != null && cacheWidth > 0 && !_mayBeAnimatedImage(path))
          ? cacheWidth
          : null;

  if (path.startsWith('data:image/')) {
    final bytes = _decodeDataUriCached(path);
    if (bytes != null) {
      return Image(
        image: ResizeImage.resizeIfNeeded(
          safeCacheWidth,
          null,
          MemoryImage(bytes),
        ),
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        opacity: opacity,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => fallback,
      );
    }
    return fallback;
  }

  if (path.startsWith('/uploads/')) {
    final fullUrl = '${TavernApiClient.instance.baseUrl}$path';
    return Image(
      image: ResizeImage.resizeIfNeeded(
        safeCacheWidth,
        null,
        portraitNetworkImage(fullUrl),
      ),
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      opacity: opacity,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => fallback,
    );
  }

  if (path.startsWith('http://') || path.startsWith('https://')) {
    return Image(
      image: ResizeImage.resizeIfNeeded(
        safeCacheWidth,
        null,
        portraitNetworkImage(path),
      ),
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      opacity: opacity,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => fallback,
    );
  }

  return Image(
    image: ResizeImage.resizeIfNeeded(
      safeCacheWidth,
      null,
      AssetImage(path),
    ),
    width: width,
    height: height,
    fit: fit,
    alignment: alignment,
    opacity: opacity,
    filterQuality: FilterQuality.high,
    gaplessPlayback: true,
    errorBuilder: (_, __, ___) => fallback,
  );
}

/// 统一角色立绘与装扮横幅组件
/// 支持静态图（PNG/JPG）、循环动图（动态 WebP/GIF）、静音循环视频（MP4/WebM）与真 Live2D（.moc3/.model3.json）
class TavernPortraitImage extends StatelessWidget {
  const TavernPortraitImage({
    super.key,
    required this.source,
    this.portraitType,
    this.portraitMeta,
    this.alignment = const Alignment(0, -0.35),
    this.fit = BoxFit.cover,
    this.opacity = 1.0,
    this.enableAnimation = true,
    this.enableVideo = true,
    this.enableLive2d = false,
    this.interactive = false,
    this.muted,
    this.allowWhenAnimationsDisabled = true,
    this.maxDecodeWidth,
    this.live2dController,
    this.fallbackPosterSource,
    this.fallbackColors = const [
      Color(0xFF1F163D),
      Color(0xFF392363),
      Color(0xFF12182D),
    ],
  });

  final String? source;
  final PortraitMediaType? portraitType;
  final PortraitMediaMeta? portraitMeta;
  final Alignment alignment;
  final BoxFit fit;
  final double opacity;
  final bool enableAnimation;
  final bool enableVideo;
  final bool enableLive2d;
  final bool interactive;
  final bool? muted;
  final bool allowWhenAnimationsDisabled;
  /// 静态图片解码像素宽度上限（用于书架卡片、缩略图按需降采样，大幅降低显存与内存占用；动图自动忽略）
  final int? maxDecodeWidth;
  final TavernLive2dController? live2dController;
  /// 当动态视频 / Live2D 未单独设置静态封面 posterUrl 时，优先使用的静态图兜底（如角色原立绘/头像）
  final String? fallbackPosterSource;
  final List<Color> fallbackColors;

  static const String defaultUserAvatar = 'assets/portraits/default_avatar.jpg';
  static const String seraphinaPortrait = 'assets/portraits/seraphina.jpg';
  static const String kurohaPortrait = 'assets/portraits/kuroha.jpg';
  static const String linwanPortrait = 'assets/portraits/linwan.jpg';
  static const String crimsonPortrait = 'assets/portraits/crimson_umbrella.jpg';
  static const String _legacySakuraBanner = 'assets/portraits/sakura_banner.jpg';
  static const String _legacySakuraBannerAnimated =
      'assets/portraits/sakura_banner.webp';
  static const String sakuraBanner = 'assets/portraits/sakura_banner_hd.jpg';
  static const String sakuraBannerAnimated =
      'assets/portraits/sakura_banner_hd.webp';
  static const String sakuraBannerAnimatedMobile =
      'assets/portraits/sakura_banner_mobile.webp';

  // 官方双端原生循环 MP4 动态立绘与本地零延迟真 2K 高清静态首帧封面
  static const String starlightOraclePortraitVideo =
      kOfficialStarlightPortraitVideo;
  static const String starlightOracleWideVideo = kOfficialStarlightWideVideo;
  static const String starlightOraclePortraitPoster =
      kOfficialStarlightPortraitPoster;
  static const String starlightOracleWidePoster = kOfficialStarlightWidePoster;

  // 官方男生旗舰「星穹幻喵 · 异瞳星魅」原分辨率竖版 MP4 + 真 2K 16:9 横版背景
  static const String astralNekoPortraitVideo =
      kOfficialAstralNekoPortraitVideo;
  static const String astralNekoPortraitPoster =
      kOfficialAstralNekoPortraitPoster;
  static const String astralNekoWideWallpaper =
      kOfficialAstralNekoWideWallpaper;

  // 官方女角色「星樱织梦 · 银发夜樱」竖版无损裁剪 MP4 + 16:9 全画幅夜樱庭院横版 MP4
  static const String sakuraStarlightPortraitVideo =
      kOfficialSakuraStarlightPortraitVideo;
  static const String sakuraStarlightWideVideo =
      kOfficialSakuraStarlightWideVideo;
  static const String sakuraStarlightPortraitPoster =
      kOfficialSakuraStarlightPortraitPoster;
  static const String sakuraStarlightWidePoster =
      kOfficialSakuraStarlightWidePoster;

  // 官方女角色「绯月狐巫 · 雪夜神社」原生 9:16 竖版 MP4 + 16:9 横版 MP4 + 2K 封面
  static const String crimsonKitsunePortraitVideo =
      kOfficialCrimsonKitsunePortraitVideo;
  static const String crimsonKitsuneWideVideo =
      kOfficialCrimsonKitsuneWideVideo;
  static const String crimsonKitsunePortraitPoster =
      kOfficialCrimsonKitsunePortraitPoster;
  static const String crimsonKitsuneWidePoster =
      kOfficialCrimsonKitsuneWidePoster;

  // 官方男角色「苍渊龙君 · 星渊古殿」原生 9:16 竖版 MP4 + 16:9 横版 MP4 + 2K 封面
  static const String abyssDragonPortraitVideo =
      kOfficialAbyssDragonPortraitVideo;
  static const String abyssDragonWideVideo =
      kOfficialAbyssDragonWideVideo;
  static const String abyssDragonPortraitPoster =
      kOfficialAbyssDragonPortraitPoster;
  static const String abyssDragonWidePoster =
      kOfficialAbyssDragonWidePoster;

  /// 将已升级为 2K 超清动态 WebP / 真 2K 横版 MP4 的历史内置资源路径自动迁移至新版破缓存路径
  static String normalizeBuiltInAsset(String raw) {
    final clean = raw.trim();
    if (clean == sakuraBanner ||
        clean == _legacySakuraBanner ||
        clean == _legacySakuraBannerAnimated) {
      return sakuraBannerAnimated;
    }
    final cleanPath = clean.split('?').first.split('#').first;
    if (cleanPath == kLegacyStarlightWideVideo ||
        cleanPath.endsWith(kLegacyStarlightWideVideo)) {
      return starlightOracleWideVideo;
    }
    if (cleanPath == kLegacyStarlightWidePoster ||
        cleanPath == kLegacyStarlightWidePosterV2) {
      return starlightOracleWidePoster;
    }
    return clean;
  }

  /// 为已升级为动态 WebP / 官方动态 MP4 的内置资源返回本地高清静态封面路径
  /// （供视频首帧缓冲零黑屏垫底、缩略图预览与圆形小头像兜底复用）
  static String? staticPosterForBuiltInAsset(String raw) {
    final clean = raw.trim();
    if (clean == sakuraBanner ||
        clean == sakuraBannerAnimated ||
        clean == sakuraBannerAnimatedMobile ||
        clean == _legacySakuraBanner ||
        clean == _legacySakuraBannerAnimated) {
      return sakuraBanner;
    }
    final cleanPath = clean.split('?').first.split('#').first;
    if (cleanPath == starlightOraclePortraitVideo ||
        cleanPath.endsWith(starlightOraclePortraitVideo) ||
        cleanPath == kOfficialStarlightPortraitMobileVideo ||
        cleanPath.endsWith(kOfficialStarlightPortraitMobileVideo) ||
        cleanPath == starlightOraclePortraitPoster) {
      return starlightOraclePortraitPoster;
    }
    if (cleanPath == starlightOracleWideVideo ||
        cleanPath.endsWith(starlightOracleWideVideo) ||
        cleanPath == kLegacyStarlightWideVideo ||
        cleanPath.endsWith(kLegacyStarlightWideVideo) ||
        cleanPath == starlightOracleWidePoster ||
        cleanPath == kLegacyStarlightWidePoster ||
        cleanPath == kLegacyStarlightWidePosterV2) {
      return starlightOracleWidePoster;
    }
    if (cleanPath == astralNekoPortraitVideo ||
        cleanPath.endsWith(astralNekoPortraitVideo) ||
        cleanPath == kOfficialAstralNekoPortraitMobileVideo ||
        cleanPath.endsWith(kOfficialAstralNekoPortraitMobileVideo) ||
        cleanPath == astralNekoPortraitPoster) {
      return astralNekoPortraitPoster;
    }
    if (cleanPath == astralNekoWideWallpaper) {
      return astralNekoWideWallpaper;
    }
    if (cleanPath == sakuraStarlightPortraitVideo ||
        cleanPath.endsWith(sakuraStarlightPortraitVideo) ||
        cleanPath == kOfficialSakuraStarlightPortraitMobileVideo ||
        cleanPath.endsWith(kOfficialSakuraStarlightPortraitMobileVideo) ||
        cleanPath == sakuraStarlightPortraitPoster) {
      return sakuraStarlightPortraitPoster;
    }
    if (cleanPath == sakuraStarlightWideVideo ||
        cleanPath.endsWith(sakuraStarlightWideVideo) ||
        cleanPath == sakuraStarlightWidePoster) {
      return sakuraStarlightWidePoster;
    }
    if (cleanPath == crimsonKitsunePortraitVideo ||
        cleanPath.endsWith(crimsonKitsunePortraitVideo) ||
        cleanPath == kOfficialCrimsonKitsunePortraitMobileVideo ||
        cleanPath.endsWith(kOfficialCrimsonKitsunePortraitMobileVideo) ||
        cleanPath == crimsonKitsunePortraitPoster) {
      return crimsonKitsunePortraitPoster;
    }
    if (cleanPath == crimsonKitsuneWideVideo ||
        cleanPath.endsWith(crimsonKitsuneWideVideo) ||
        cleanPath == crimsonKitsuneWidePoster) {
      return crimsonKitsuneWidePoster;
    }
    if (cleanPath == abyssDragonPortraitVideo ||
        cleanPath.endsWith(abyssDragonPortraitVideo) ||
        cleanPath == kOfficialAbyssDragonPortraitMobileVideo ||
        cleanPath.endsWith(kOfficialAbyssDragonPortraitMobileVideo) ||
        cleanPath == abyssDragonPortraitPoster) {
      return abyssDragonPortraitPoster;
    }
    if (cleanPath == abyssDragonWideVideo ||
        cleanPath.endsWith(abyssDragonWideVideo) ||
        cleanPath == abyssDragonWidePoster) {
      return abyssDragonWidePoster;
    }
    return null;
  }

  /// 手机网页端轻量化动态资源路由：
  /// - 樱粉 1080×1558×42 帧（269.6MB RGBA）自动切至 480×692×21 帧手机动态版（26.6MB RGBA，省 90% 内存且保留流畅动画）
  /// - 官方 9.3MB/22.5MB MP4 自动切至 2.0MB 540×960 轻流版
  static String adaptAssetForMobileWeb(String raw) {
    final clean = raw.trim();
    if (clean == sakuraBannerAnimated || clean == _legacySakuraBannerAnimated) {
      return sakuraBannerAnimatedMobile;
    }
    return resolveMobileWebVideoVariant(clean);
  }

  /// 为官方内置动态立绘构造标准 PortraitMediaMeta（含静态封面、循环参数及双比例横版大背景自动配对）
  static PortraitMediaMeta buildBuiltInMeta(String assetPath) {
    final clean = assetPath.trim();
    final type = PortraitMediaTypeExt.inferFromUrl(clean);
    final pairedWide = inferPairedWideMediaUrl(clean) ?? '';
    final pairedWidePoster = inferPairedWidePosterUrl(clean) ?? '';
    if (!type.isDynamic && pairedWide.isEmpty) return PortraitMediaMeta.empty;
    final portraitSrc = inferPairedPortraitMediaUrl(clean) ?? clean;
    final poster = staticPosterForBuiltInAsset(portraitSrc) ?? '';
    return PortraitMediaMeta(
      mediaUrl: portraitSrc,
      posterUrl: poster,
      wideMediaUrl: pairedWide,
      widePosterUrl: pairedWidePoster,
      format: PortraitMediaTypeExt.inferFormatFromUrl(portraitSrc),
      loop: true,
      muted: true,
    );
  }

  /// 判断资源是否为内置竖版动态主题立绘（电脑宽屏时应采用双层景深舞台避免拉伸放大）
  static bool isBuiltInPortraitDynamic(String raw) {
    final clean = raw.trim();
    return clean == sakuraBannerAnimated ||
        clean == sakuraBannerAnimatedMobile ||
        clean == _legacySakuraBannerAnimated ||
        clean == sakuraBanner ||
        clean == _legacySakuraBanner;
  }
  static const String azureBanner = 'assets/portraits/azure_banner.jpg';
  static const String sweetMaidPortrait = 'assets/portraits/sweet_maid.jpg';
  static const String snowFoxPortrait = 'assets/portraits/snow_fox.jpg';
  static const String peachSpritePortrait = 'assets/portraits/peach_sprite.jpg';
  static const String immortalSagePortrait = 'assets/portraits/immortal_sage.jpg';
  static const String silverButlerPortrait = 'assets/portraits/silver_butler.jpg';
  static const String crimsonDukePortrait = 'assets/portraits/crimson_duke.jpg';
  static const String goldenPrincePortrait = 'assets/portraits/golden_prince.jpg';
  static const String velvetGamblerPortrait = 'assets/portraits/velvet_gambler.jpg';
  static const String fallenSeraphPortrait = 'assets/portraits/fallen_seraph.jpg';
  static const String rainRoninPortrait = 'assets/portraits/rain_ronin.png';

  // 8 张 1920×1080 大师级高清二次元场景壁纸
  static const String moonlitTavernWallpaper = 'assets/wallpapers/moonlit_tavern.jpg';
  static const String sakuraWindowWallpaper = 'assets/wallpapers/sakura_window.jpg';
  static const String cyberNeonWallpaper = 'assets/wallpapers/cyber_neon.jpg';
  static const String azureCrossingWallpaper = 'assets/wallpapers/azure_crossing.jpg';
  static const String sunsetShoreWallpaper = 'assets/wallpapers/sunset_shore.jpg';
  static const String starryTowerWallpaper = 'assets/wallpapers/starry_tower.jpg';
  static const String auroraSnowWallpaper = 'assets/wallpapers/aurora_snow.jpg';
  static const String sakuraStationWallpaper = 'assets/wallpapers/sakura_station.jpg';

  static const List<({String label, String assetPath})> builtInWallpapers = [
    (label: '星海圣殿', assetPath: starlightOracleWideVideo),
    (label: '星穹幻喵', assetPath: astralNekoWideWallpaper),
    (label: '月夜彩窗', assetPath: moonlitTavernWallpaper),
    (label: '樱落花窗', assetPath: sakuraWindowWallpaper),
    (label: '晴空海道', assetPath: azureCrossingWallpaper),
    (label: '暮色余晖', assetPath: sunsetShoreWallpaper),
    (label: '极光雪夜', assetPath: auroraSnowWallpaper),
    (label: '赛博幻夜', assetPath: cyberNeonWallpaper),
    (label: '海上樱站', assetPath: sakuraStationWallpaper),
    (label: '星尘铁塔', assetPath: starryTowerWallpaper),
  ];

  static const List<({String label, String assetPath})> builtInPortraits = [
    (label: '星海圣咏·双版', assetPath: starlightOraclePortraitVideo),
    (label: '星穹幻喵·双版', assetPath: astralNekoPortraitVideo),
    (label: '星樱织梦·双版', assetPath: sakuraStarlightPortraitVideo),
    (label: '绯月狐巫·双版', assetPath: crimsonKitsunePortraitVideo),
    (label: '苍渊龙君·双版', assetPath: abyssDragonPortraitVideo),
    (label: '音律樱粉', assetPath: sakuraBannerAnimated),
    (label: '银曜执事', assetPath: silverButlerPortrait),
    (label: '绯夜公爵', assetPath: crimsonDukePortrait),
    (label: '圣光王子', assetPath: goldenPrincePortrait),
    (label: '诡牌赌徒', assetPath: velvetGamblerPortrait),
    (label: '堕羽圣徒', assetPath: fallenSeraphPortrait),
    (label: '雨夜浪客', assetPath: rainRoninPortrait),
    (label: '青莲谪仙', assetPath: immortalSagePortrait),
    (label: '甜莓女仆', assetPath: sweetMaidPortrait),
    (label: '霜雪狐娘', assetPath: snowFoxPortrait),
    (label: '蜜桃精灵', assetPath: peachSpritePortrait),
    (label: '星渊占星', assetPath: seraphinaPortrait),
    (label: '碧蓝夏空', assetPath: azureBanner),
    (label: '霓虹雨夜', assetPath: kurohaPortrait),
    (label: '夜雪纸伞', assetPath: linwanPortrait),
    (label: '绯夜暗伞', assetPath: crimsonPortrait),
  ];

  @override
  Widget build(BuildContext context) {
    final gradientFallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: fallbackColors,
        ),
      ),
    );

    final meta = portraitMeta ?? PortraitMediaMeta.empty;
    final rawPath = source?.trim() ?? '';
    final path = enableAnimation
        ? normalizeBuiltInAsset(rawPath)
        : (staticPosterForBuiltInAsset(rawPath) ?? rawPath);
    final rawMediaUrl = meta.mediaUrl.trim();
    final mediaUrl = enableAnimation
        ? normalizeBuiltInAsset(rawMediaUrl)
        : (staticPosterForBuiltInAsset(rawMediaUrl) ?? rawMediaUrl);
    final effectiveCandidate = meta.modelJsonUrl.isNotEmpty
        ? meta.modelJsonUrl
        : (mediaUrl.isNotEmpty ? mediaUrl : path);
    if (effectiveCandidate.isEmpty) return gradientFallback;

    final resolvedType = portraitType != null &&
            portraitType != PortraitMediaType.image
        ? portraitType!
        : PortraitMediaTypeExt.inferFromUrl(effectiveCandidate);

    final mobileWeb = isMobileWebViewport(context);
    final mobileDecodeCap = isConstrainedInAppWebView ? 768 : 960;
    final effectiveMaxDecodeWidth = mobileWeb
        ? (maxDecodeWidth == null
            ? mobileDecodeCap
            : maxDecodeWidth!.clamp(96, mobileDecodeCap))
        : maxDecodeWidth;

    final clampedOpacity = opacity.clamp(0.0, 1.0);
    final opacityAnim =
        clampedOpacity < 0.999 ? AlwaysStoppedAnimation<double>(clampedOpacity) : null;

    final rawFallbackPoster = (fallbackPosterSource ?? '').trim();
    final safeFallbackPoster =
        rawFallbackPoster.isNotEmpty && isRenderableImageUrl(rawFallbackPoster)
            ? normalizeBuiltInAsset(rawFallbackPoster)
            : '';
    final posterPath = meta.posterUrl.trim().isNotEmpty
        ? normalizeBuiltInAsset(meta.posterUrl.trim())
        : (staticPosterForBuiltInAsset(effectiveCandidate) ?? safeFallbackPoster);
    final hasStaticPoster =
        posterPath.isNotEmpty && isRenderableImageUrl(posterPath);
    final Widget posterOrGradient = hasStaticPoster
        ? _buildFlexibleImage(
            path: posterPath,
            fit: fit,
            alignment: alignment,
            cacheWidth: effectiveMaxDecodeWidth,
            opacity: opacityAnim,
            fallback: gradientFallback,
          )
        : gradientFallback;

    if (resolvedType == PortraitMediaType.video) {
      final rawVideoSrc =
          meta.mediaUrl.trim().isNotEmpty ? meta.mediaUrl.trim() : path;
      final normalizedVideo = normalizeBuiltInAsset(rawVideoSrc);
      final routedVideo = mobileWeb
          ? adaptAssetForMobileWeb(normalizedVideo)
          : normalizedVideo;
      final videoUrl = resolveTavernMediaUrl(routedVideo);
      // 微信 XWeb / QQ / 微博等内置浏览器禁止在 CanvasKit WebGL 下叠挂 `<video>` HtmlElementView，
      // 自动平滑回退高清静态封面，彻底避免渲染进程被系统杀崩
      final canRenderVideo =
          enableVideo && (!mobileWeb || !isConstrainedInAppWebView);
      if (canRenderVideo && videoUrl.isNotEmpty) {
        return PlatformLoopingVideoView(
          url: videoUrl,
          alignment: alignment,
          muted: muted ?? meta.muted,
          fallback: posterOrGradient,
        );
      }
      // 若视频列表卡在真手机系统浏览器下被限流（enableVideo=false）且用户自建 MP4 没有静态封面，
      // 在非受限 WebView 环境下自动启用「首帧定格静态模式 (autoplay=false)」，绝不退化成纯紫空白块！
      if (!hasStaticPoster && !isConstrainedInAppWebView && videoUrl.isNotEmpty) {
        return PlatformLoopingVideoView(
          url: videoUrl,
          alignment: alignment,
          muted: true,
          autoplay: false,
          fallback: gradientFallback,
        );
      }
      return posterOrGradient;
    }

    if (resolvedType == PortraitMediaType.live2d) {
      final live2dFallback = posterPath.isNotEmpty &&
              isRenderableImageUrl(posterPath)
          ? posterOrGradient
          : Stack(
              fit: StackFit.expand,
              children: [
                gradientFallback,
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.auto_awesome_motion_rounded,
                        size: 36,
                        color: Colors.white.withOpacityCompat(0.72),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Live2D 骨骼立绘',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white.withOpacityCompat(0.82),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );

      if (enableLive2d && (!mobileWeb || !isConstrainedInAppWebView)) {
        final playerId =
            'l2d_${Object.hash(path, meta.modelJsonUrl, meta.bundleId)}';
        final playerUrl = meta.buildLive2dPlayerUrl(
          path,
          playerId: playerId,
          interactiveOverride: interactive,
        );
        if (playerUrl.isNotEmpty) {
          return PlatformLive2dView(
            playerUrl: playerUrl,
            playerId: playerId,
            interactive: interactive,
            controller: live2dController,
            fallback: live2dFallback,
          );
        }
      }
      return live2dFallback;
    }

    // 静态图片与循环动图（WebP / GIF / APNG）由 Flutter Image 原生解码并自动循环播放
    // 手机网页端自动把超重动态 WebP 路由到 480×692 手机轻盈动态版，避免 270MB 帧缓冲 OOM
    final rawImagePath = path.isNotEmpty ? path : mediaUrl;
    final imagePath = (mobileWeb && enableAnimation)
        ? adaptAssetForMobileWeb(rawImagePath)
        : rawImagePath;
    Widget imageWidget = _buildFlexibleImage(
      path: imagePath,
      fit: fit,
      alignment: alignment,
      cacheWidth: resolvedType == PortraitMediaType.animatedImage
          ? null
          : effectiveMaxDecodeWidth,
      opacity: opacityAnim,
      fallback: gradientFallback,
    );

    if (resolvedType == PortraitMediaType.animatedImage && enableAnimation) {
      // 加固：Android 开启「移除动画」或「过渡动画缩放=0」时，Flutter Image 默认会把动态 WebP/GIF
      // 暂停在首帧；局部覆写 disableAnimations=false 确保用户主动启用的动态立绘与主题正常循环播放
      final mq = MediaQuery.maybeOf(context);
      if (allowWhenAnimationsDisabled && mq != null && mq.disableAnimations) {
        imageWidget = MediaQuery(
          data: mq.copyWith(disableAnimations: false),
          child: imageWidget,
        );
      }
      // 隔离动图每帧纹理刷新，避免触发父级遮罩与前景文案重复光栅化
      imageWidget = RepaintBoundary(child: imageWidget);
    }

    return imageWidget;
  }
}

/// 圆形二次元头像组件（支持静态图、动态 WebP/GIF、循环 MP4/WebM 视频与 Live2D 头部裁切，以及 B站风头像框挂件）
class TavernUserAvatar extends StatelessWidget {
  const TavernUserAvatar({
    super.key,
    required this.source,
    required this.fallbackText,
    required this.accentColor,
    this.radius = 21,
    this.borderWidth = 1.6,
    this.frameStyle,
    this.portraitType,
    this.portraitMeta,
    this.enableDynamicMedia = true,
    this.alignment = const Alignment(0, -0.42),
    this.useDefaultUserAvatarFallback = true,
  });

  final String? source;
  final String fallbackText;
  final Color accentColor;
  final double radius;
  final double borderWidth;
  final AvatarFrameStyle? frameStyle;
  final PortraitMediaType? portraitType;
  final PortraitMediaMeta? portraitMeta;
  final bool enableDynamicMedia;
  final Alignment alignment;
  final bool useDefaultUserAvatarFallback;

  @override
  Widget build(BuildContext context) {
    final size = radius * 2;
    final meta = portraitMeta ?? PortraitMediaMeta.empty;
    final rawSource = source?.trim() ?? '';
    final resolvedMedia = meta.resolveMediaUrl(rawSource).trim();
    final effectiveCandidate = resolvedMedia.isNotEmpty ? resolvedMedia : rawSource;

    final resolvedType = portraitType != null &&
            portraitType != PortraitMediaType.image
        ? portraitType!
        : (effectiveCandidate.isNotEmpty
            ? PortraitMediaTypeExt.inferFromUrl(effectiveCandidate)
            : PortraitMediaType.image);

    final safeFirstChar =
        fallbackText.trim().isNotEmpty ? fallbackText.trim().characters.first : '酒';
    final Widget letterFallback = Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accentColor.withAlpha(205),
            accentColor.withAlpha(115),
          ],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        safeFirstChar,
        style: TextStyle(
          fontSize: radius * 0.8,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );

    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final avatarCacheWidth = (size * dpr).clamp(96.0, 256.0).round();

    final posterPath = meta.posterUrl.trim().isNotEmpty
        ? meta.posterUrl.trim()
        : (TavernPortraitImage.staticPosterForBuiltInAsset(effectiveCandidate) ??
            '');
    final Widget posterOrFallback = posterPath.isNotEmpty &&
            isRenderableImageUrl(posterPath)
        ? _buildFlexibleImage(
            path: posterPath,
            width: size,
            height: size,
            cacheWidth: avatarCacheWidth,
            fit: BoxFit.cover,
            alignment: alignment,
            fallback: letterFallback,
          )
        : letterFallback;

    final mobileWeb = isMobileWebViewport(context);
    // 手机网页端小圆头像统一使用高清静态首帧裁切，绝不为 40px 头像额外开辟 <video>/Live2D WebGL 表面或整包解码动图
    final effectiveDynamic = enableDynamicMedia && !mobileWeb;

    Widget avatarMedia;
    if (resolvedType == PortraitMediaType.video && effectiveCandidate.isNotEmpty) {
      final hasPoster =
          posterPath.isNotEmpty && isRenderableImageUrl(posterPath);
      if (effectiveDynamic || (!hasPoster && !mobileWeb)) {
        final resolvedVideoUrl = resolveTavernMediaUrl(effectiveCandidate);
        avatarMedia = SizedBox(
          width: size,
          height: size,
          child: PlatformLoopingVideoView(
            url: resolvedVideoUrl,
            alignment: alignment,
            muted: true,
            autoplay: effectiveDynamic,
            circular: true,
            fallback: posterOrFallback,
          ),
        );
      } else {
        avatarMedia = posterOrFallback;
      }
    } else if (resolvedType == PortraitMediaType.live2d &&
        effectiveCandidate.isNotEmpty) {
      if (effectiveDynamic) {
        final playerId =
            'l2d_av_${Object.hash(effectiveCandidate, meta.modelJsonUrl, meta.bundleId)}';
        final playerUrl = meta.buildLive2dPlayerUrl(
          effectiveCandidate,
          playerId: playerId,
          interactiveOverride: false,
        );
        avatarMedia = playerUrl.isNotEmpty
            ? SizedBox(
                width: size,
                height: size,
                child: PlatformLive2dView(
                  playerUrl: playerUrl,
                  playerId: playerId,
                  interactive: false,
                  circular: true,
                  fallback: posterOrFallback,
                ),
              )
            : posterOrFallback;
      } else {
        avatarMedia = posterOrFallback;
      }
    } else {
      final imageCandidate = effectiveCandidate.isNotEmpty &&
              isRenderableImageUrl(effectiveCandidate)
          ? (effectiveDynamic
              ? TavernPortraitImage.normalizeBuiltInAsset(effectiveCandidate)
              : (TavernPortraitImage.staticPosterForBuiltInAsset(
                      effectiveCandidate) ??
                  effectiveCandidate))
          : (posterPath.isNotEmpty && isRenderableImageUrl(posterPath)
              ? posterPath
              : (useDefaultUserAvatarFallback
                  ? TavernPortraitImage.defaultUserAvatar
                  : ''));

      if (imageCandidate.isEmpty) {
        avatarMedia = letterFallback;
      } else {
        final imgType = PortraitMediaTypeExt.inferFromUrl(imageCandidate);
        final isAnim = (resolvedType == PortraitMediaType.animatedImage ||
                imgType == PortraitMediaType.animatedImage) &&
            effectiveDynamic;
        Widget img = _buildFlexibleImage(
          path: imageCandidate,
          width: size,
          height: size,
          cacheWidth: isAnim ? null : avatarCacheWidth,
          fit: BoxFit.cover,
          alignment: alignment,
          fallback: letterFallback,
        );
        if (isAnim) {
          final mq = MediaQuery.maybeOf(context);
          if (mq != null && mq.disableAnimations) {
            img = MediaQuery(
              data: mq.copyWith(disableAnimations: false),
              child: img,
            );
          }
          img = RepaintBoundary(child: img);
        }
        avatarMedia = img;
      }
    }

    final activeFrame = frameStyle;
    if (activeFrame == null || activeFrame == AvatarFrameStyle.minimalist) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: Colors.white.withAlpha(130),
            width: borderWidth,
          ),
        ),
        child: ClipOval(child: avatarMedia),
      );
    }

    // B站风炫彩双环头像挂件 + 右下角主题小徽章
    final (List<Color> ringColors, IconData badgeIcon) = switch (activeFrame) {
      AvatarFrameStyle.starlightOracle => (
          const [Color(0xFFF48FB1), Color(0xFFF5D08A), Color(0xFFC4B5FD)],
          Icons.auto_awesome_rounded,
        ),
      AvatarFrameStyle.astralPrism => (
          const [Color(0xFF4F75FF), Color(0xFFE048B8), Color(0xFFFFC857)],
          Icons.auto_awesome_rounded,
        ),
      AvatarFrameStyle.sakuraMusic => (
          const [Color(0xFFFB7299), Color(0xFFFFC2D4), Color(0xFFA78BFA)],
          Icons.music_note_rounded,
        ),
      AvatarFrameStyle.sweetRibbon => (
          const [Color(0xFFF45B84), Color(0xFFFFB5C8), Color(0xFFFDE68A)],
          Icons.favorite_rounded,
        ),
      AvatarFrameStyle.snowKitsune => (
          const [Color(0xFF8B6DFF), Color(0xFFC4B5FD), Color(0xFF7DD3FC)],
          Icons.ac_unit_rounded,
        ),
      AvatarFrameStyle.peachBlossom => (
          const [Color(0xFFFF7B54), Color(0xFFFFB26B), Color(0xFFFFD56F)],
          Icons.local_florist_rounded,
        ),
      AvatarFrameStyle.immortalJade => (
          const [Color(0xFF1E968A), Color(0xFF67C8BE), Color(0xFFE0F2FE)],
          Icons.spa_rounded,
        ),
      AvatarFrameStyle.royalGold => (
          const [Color(0xFFC89236), Color(0xFFF3DC9B), Color(0xFF72C69B)],
          Icons.workspace_premium_rounded,
        ),
      AvatarFrameStyle.crimsonRose => (
          const [Color(0xFFD93B63), Color(0xFFE8BE6E), Color(0xFF7E1D39)],
          Icons.auto_awesome_rounded,
        ),
      AvatarFrameStyle.sunlitCrown => (
          const [Color(0xFFD69A32), Color(0xFF5FA8F5), Color(0xFFFDE68A)],
          Icons.diamond_rounded,
        ),
      AvatarFrameStyle.emeraldSpade => (
          const [Color(0xFF129880), Color(0xFFD9A441), Color(0xFF6EE7B7)],
          Icons.casino_rounded,
        ),
      AvatarFrameStyle.fallenHalo => (
          const [Color(0xFFF43F8E), Color(0xFF5B8DEF), Color(0xFFF8D07A)],
          Icons.flare_rounded,
        ),
      AvatarFrameStyle.crimsonBlade => (
          const [Color(0xFFE05263), Color(0xFF9FB6D4), Color(0xFFFCA5A5)],
          Icons.nights_stay_rounded,
        ),
      AvatarFrameStyle.starlightGold => (
          const [Color(0xFFFBBF24), Color(0xFF9D8CFF), Color(0xFF60A5FA)],
          Icons.auto_awesome_rounded,
        ),
      AvatarFrameStyle.azureHalo => (
          const [Color(0xFF2EA8FF), Color(0xFF67E8F9), Color(0xFFA5F3FC)],
          Icons.wb_sunny_rounded,
        ),
      AvatarFrameStyle.cyberNeon => (
          const [Color(0xFFFF2E93), Color(0xFF00F0FF), Color(0xFF8B5CF6)],
          Icons.bolt_rounded,
        ),
      AvatarFrameStyle.crimsonSeal => (
          const [Color(0xFFD94E4E), Color(0xFFF59E0B), Color(0xFFFCA5A5)],
          Icons.local_florist_rounded,
        ),
      AvatarFrameStyle.moonlitWindow => (
          const [Color(0xFFB48CFF), Color(0xFFFB7299), Color(0xFF72D6FF)],
          Icons.nights_stay_rounded,
        ),
      AvatarFrameStyle.sakuraLattice => (
          const [Color(0xFFE85583), Color(0xFFFFB8CC), Color(0xFFFDE68A)],
          Icons.local_florist_rounded,
        ),
      AvatarFrameStyle.azureHorizon => (
          const [Color(0xFF1E87E6), Color(0xFF5AD2F4), Color(0xFFB8ECFF)],
          Icons.water_drop_rounded,
        ),
      AvatarFrameStyle.sunsetGlow => (
          const [Color(0xFFFF8A5B), Color(0xFFF7C968), Color(0xFFFF5E8E)],
          Icons.wb_twilight_rounded,
        ),
      AvatarFrameStyle.auroraCrystal => (
          const [Color(0xFF47E3C2), Color(0xFF60B2FF), Color(0xFFC4B5FD)],
          Icons.ac_unit_rounded,
        ),
      AvatarFrameStyle.minimalist => (
          [accentColor, accentColor],
          Icons.circle,
        ),
    };

    final outerSize = size + 8;
    final badgeSize = (radius * 0.70).clamp(13.5, 20.5);

    return SizedBox(
      width: outerSize,
      height: outerSize,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          // 炫彩晶石双层外环挂件（带金属高光柔和扩散）
          Container(
            width: outerSize,
            height: outerSize,
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  ...ringColors,
                  Color.lerp(ringColors[1], Colors.white, 0.45)!,
                  ringColors.first,
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: ringColors.first.withAlpha(110),
                  blurRadius: 11,
                  spreadRadius: 0.6,
                ),
                BoxShadow(
                  color: ringColors[1].withAlpha(65),
                  blurRadius: 4,
                  offset: const Offset(0, 1.5),
                ),
              ],
            ),
            child: Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Colors.white,
                    Color.lerp(Colors.white, ringColors[1], 0.25)!,
                  ],
                ),
              ),
              child: ClipOval(child: avatarMedia),
            ),
          ),
          // 右下角立体挂件徽标
          Positioned(
            right: -1.5,
            bottom: -1.5,
            child: Container(
              width: badgeSize,
              height: badgeSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [ringColors.first, ringColors[1]],
                ),
                border: Border.all(color: Colors.white, width: 1.4),
                boxShadow: [
                  BoxShadow(
                    color: ringColors.first.withAlpha(120),
                    blurRadius: 5,
                    offset: const Offset(0, 1.5),
                  ),
                ],
              ),
              alignment: Alignment.center,
              child: Icon(
                badgeIcon,
                size: badgeSize * 0.60,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 电脑宽屏专属「双层景深超清动态立绘舞台」
/// - 底层：使用同源 2K 静态母版做电影大光圈景深虚化全景衬底，色调 100% 融为一体且无黑边
/// - 中层：以 BoxFit.fitHeight 无拉伸完整展示 1080×1558 超清动态 WebP，向下超采样实现发丝级锐度
/// - 两侧使用平滑水平羽化 ShaderMask 丝滑融入暖阳景深底衬，并支持双层 2.5D 鼠标景深视差
class WideDynamicPortraitStage extends StatelessWidget {
  const WideDynamicPortraitStage({
    super.key,
    required this.animatedSource,
    this.backdropSource,
    this.portraitAlignment = const Alignment(-0.08, 0.0),
    this.parallax = Offset.zero,
    this.blurSigma = 28.0,
    this.backdropDim = 0.24,
  });

  final String animatedSource;
  final String? backdropSource;
  final Alignment portraitAlignment;
  final Offset parallax;
  final double blurSigma;
  final double backdropDim;

  @override
  Widget build(BuildContext context) {
    final normalizedAnim = TavernPortraitImage.normalizeBuiltInAsset(animatedSource);
    final resolvedBackdrop = (backdropSource?.trim().isNotEmpty ?? false)
        ? backdropSource!.trim()
        : (TavernPortraitImage.staticPosterForBuiltInAsset(normalizedAnim) ??
            normalizedAnim);

    final effectiveBlurSigma =
        isWindowsDesktopApp ? blurSigma.clamp(0.0, 14.0) : blurSigma;
    final staticBackdropImg = TavernPortraitImage(
      source: resolvedBackdrop,
      enableAnimation: false,
      maxDecodeWidth: 960,
      alignment: const Alignment(0.0, -0.35),
      fit: BoxFit.cover,
    );
    final foregroundPortrait = LayoutBuilder(
      builder: (context, constraints) {
        final h = constraints.maxHeight;
        // 保持 1080:1558 原始立绘宽高比，在任意宽屏高度下绝不拉伸变糊或切头切脸
        final idealW =
            (h * (1080.0 / 1558.0)).clamp(320.0, constraints.maxWidth);
        return Align(
          alignment: portraitAlignment,
          child: SizedBox(
            width: idealW,
            height: h,
            child: ShaderMask(
              shaderCallback: (rect) => const LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: [0.0, 0.14, 0.86, 1.0],
                colors: [
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
              ).createShader(rect),
              blendMode: BlendMode.dstIn,
              child: TavernPortraitImage(
                source: normalizedAnim,
                fit: BoxFit.fitHeight,
                alignment: Alignment.topCenter,
                maxDecodeWidth: null,
              ),
            ),
          ),
        );
      },
    );

    return ValueListenableBuilder<bool>(
      valueListenable: desktopResizingNotifier,
      child: foregroundPortrait,
      builder: (context, isResizing, staticForeground) {
        final bgLayer = (isResizing || effectiveBlurSigma <= 0.5)
            ? staticBackdropImg
            : RepaintBoundary(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(
                    sigmaX: effectiveBlurSigma,
                    sigmaY: effectiveBlurSigma,
                    tileMode: TileMode.clamp,
                  ),
                  child: staticBackdropImg,
                ),
              );
        final veilDim = isResizing
            ? (backdropDim + 0.12).clamp(0.0, 0.65)
            : backdropDim;
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. 同源 2K 全景大光圈景深虚化层（窗口缩放期间自动跳过昂贵全屏离屏模糊 FBO 重建）
              AnimatedContainer(
                duration: isResizing
                    ? Duration.zero
                    : const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                transform: Matrix4.identity()
                  ..translateByDouble(
                    -parallax.dx * 8.0,
                    -parallax.dy * 5.0,
                    0.0,
                    1.0,
                  )
                  ..scaleByDouble(1.09, 1.09, 1.0, 1.0),
                transformAlignment: Alignment.center,
                child: bgLayer,
              ),

              // 轻柔暖樱环境调色，让虚化背景与清晰主体拉开自然空间层次
              if (veilDim > 0)
                IgnorePointer(
                  child: ColoredBox(
                    color: const Color(0xFF1A101B).withOpacityCompat(veilDim),
                  ),
                ),

              // 2. 黄金位 1:1 零拉伸超清动态立绘主体（fitHeight 向下超采样 + 水平双边柔和羽化 + 立体前景视差）
              AnimatedContainer(
                duration: isResizing
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                transform: Matrix4.identity()
                  ..translateByDouble(
                    -parallax.dx * 15.0,
                    -parallax.dy * 7.0,
                    0.0,
                    1.0,
                  )
                  ..scaleByDouble(1.025, 1.025, 1.0, 1.0),
                transformAlignment: Alignment.center,
                child: staticForeground,
              ),
            ],
          ),
        );
      },
    );
  }
}
