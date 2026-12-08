import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

bool get supportsPortraitCache =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Android 图片、视频及 Live2D 共用磁盘缓存，容量由原生 HTTP 缓存统一管理。
class PortraitCache {
  static const channel = MethodChannel('icu.moyubooks.tavern/portrait_cache');

  static Future<Uint8List> imageBytes(String url) async {
    try {
      final bytes =
          await channel.invokeMethod<Uint8List>('imageBytes', {'url': url});
      if (bytes != null && bytes.isNotEmpty) return bytes;
    } on PlatformException {
      // 磁盘不可写或原生缓存暂时失败时，继续使用网络图片。
    } on MissingPluginException {
      // 兼容不具备原生宿主的运行环境。
    }
    final response =
        await http.get(Uri.parse(url)).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw StateError('图片加载失败');
    }
    return response.bodyBytes;
  }

  static Future<int> size() async {
    final info = await channel.invokeMapMethod<String, dynamic>('info');
    return (info?['bytes'] as num?)?.toInt() ?? 0;
  }

  static Future<void> clear() async {
    await channel.invokeMethod<void>('clear');
    PaintingBinding.instance.imageCache.clear();
  }
}

ImageProvider portraitNetworkImage(String url) =>
    supportsPortraitCache ? CachedPortraitImage(url) : NetworkImage(url);

/// 以 URL 复用 Flutter 解码缓存，冷启动或内存释放后从原生磁盘缓存恢复原图与动图。
@immutable
class CachedPortraitImage extends ImageProvider<CachedPortraitImage> {
  const CachedPortraitImage(this.url);
  final String url;

  @override
  Future<CachedPortraitImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          CachedPortraitImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1,
        debugLabel: url,
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      return await decode(await ui.ImmutableBuffer.fromUint8List(
        await PortraitCache.imageBytes(url),
      ));
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is CachedPortraitImage && other.url == url;

  @override
  int get hashCode => Object.hash(CachedPortraitImage, url);
}
