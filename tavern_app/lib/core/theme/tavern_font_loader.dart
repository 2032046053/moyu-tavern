import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import '../network/tavern_api_client.dart';
import 'tavern_font.dart';
import 'tavern_font_cache.dart';

/// 每当一款云端高定字体完成注册进入 Flutter 引擎时自增，驱动根部 Theme 零闪烁热切换字形
final ValueNotifier<int> tavernFontVersionNotifier = ValueNotifier<int>(0);

/// 当前正在后台拉取的字体集合（用于在设置页 / 字体工坊展示轻柔下载中状态）
final ValueNotifier<Set<TavernFontPreset>> tavernLoadingFontsNotifier =
    ValueNotifier<Set<TavernFontPreset>>(<TavernFontPreset>{});

final Set<TavernFontPreset> _loadedPresets = <TavernFontPreset>{
  TavernFontPreset.systemDefault,
};
final Map<TavernFontPreset, Future<bool>> _inFlightLoads =
    <TavernFontPreset, Future<bool>>{};

bool _isFontLoaderWidgetTest() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

bool isTavernFontReady(TavernFontPreset preset) =>
    !preset.isCloudFont || _loadedPresets.contains(preset);

/// 按需加载并注册官方精选字体（Windows / Android / Web 三端通用）：
/// 1. Native 端优先读本地磁盘缓存，秒级离线恢复；
/// 2. 未命中则从自建站 `/api/fonts/<id>` 拉取（国内三端零墙直连 + 30 天强缓存）；
/// 3. 通过 Flutter 原生 `FontLoader` 热注入渲染引擎并广播刷新。
Future<bool> ensureTavernFontLoaded(TavernFontPreset preset) async {
  if (!preset.isCloudFont) return true;
  if (_loadedPresets.contains(preset)) return true;
  if (_isFontLoaderWidgetTest()) return false;

  final existing = _inFlightLoads[preset];
  if (existing != null) return existing;

  final future = _loadFontInternal(preset);
  _inFlightLoads[preset] = future;
  try {
    return await future;
  } finally {
    _inFlightLoads.remove(preset);
  }
}

Future<bool> _loadFontInternal(TavernFontPreset preset) async {
  final cloudId = preset.cloudId;
  final family = preset.registeredFamily;
  if (cloudId == null || family == null) return true;

  tavernLoadingFontsNotifier.value = <TavernFontPreset>{
    ...tavernLoadingFontsNotifier.value,
    preset,
  };

  try {
    Uint8List? bytes = await readCachedFontBytes(cloudId);
    if (bytes == null) {
      final baseUrl = TavernApiClient.instance.baseUrl.trim();
      if (baseUrl.isEmpty) return false;
      final cleanBase = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      final uri = Uri.parse('$cleanBase/api/fonts/$cloudId');
      final response = await http
          .get(uri)
          .timeout(const Duration(seconds: 45));
      if (response.statusCode != 200 || response.bodyBytes.length < 16 * 1024) {
        return false;
      }
      bytes = response.bodyBytes;
      // 异步写入本地持久化磁盘缓存，不阻塞当前首帧渲染
      writeCachedFontBytes(cloudId, bytes);
    }

    final loader = FontLoader(family);
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
    _loadedPresets.add(preset);
    tavernFontVersionNotifier.value = tavernFontVersionNotifier.value + 1;
    return true;
  } catch (_) {
    return false;
  } finally {
    final next = <TavernFontPreset>{...tavernLoadingFontsNotifier.value}
      ..remove(preset);
    tavernLoadingFontsNotifier.value = next;
  }
}
