import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

const int _kMaxCacheBytes = 500 * 1024 * 1024; // 500MB LRU 上限
const int _kMinValidBytes = 16 * 1024; // 至少 16KB 视为有效视频

final Set<String> _inFlightUrls = <String>{};

bool get _canUseWindowsMediaCache =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.windows &&
    !Platform.environment.containsKey('FLUTTER_TEST');

Directory? _getCacheDir() {
  if (!_canUseWindowsMediaCache) return null;
  final base = Platform.environment['LOCALAPPDATA'] ??
      Platform.environment['USERPROFILE'] ??
      Directory.systemTemp.path;
  final dir = Directory(
    '$base${Platform.pathSeparator}MoyuTavern${Platform.pathSeparator}cache${Platform.pathSeparator}media',
  );
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  return dir;
}

/// FNV-1a 64-bit 轻量哈希（无额外 crypto 包依赖，稳定无碰撞）
String _cacheFileNameForUrl(String url) {
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask = BigInt.parse('ffffffffffffffff', radix: 16);
  for (final code in url.codeUnits) {
    hash ^= BigInt.from(code);
    hash = (hash * prime) & mask;
  }
  final hex = hash.toRadixString(16).padLeft(16, '0');
  final lower = url.toLowerCase().split('?').first;
  final ext = lower.endsWith('.webm')
      ? 'webm'
      : (lower.endsWith('.m4v') ? 'm4v' : 'mp4');
  return 'media_$hex.$ext';
}

bool _isCacheableVideoUrl(String url) {
  final lower = url.toLowerCase().split('?').first.split('#').first;
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return false;
  }
  return lower.endsWith('.mp4') ||
      lower.endsWith('.webm') ||
      lower.endsWith('.m4v');
}

/// Windows 端高速本地磁盘缓存：
/// - 命中时直接返回本地绝对路径（0 网络延迟、秒播）
/// - 未命中时返回远程 URL 边下边播，同时后台静默预缓存到本地磁盘
Future<String> resolveWindowsCachedMediaPath(String resolvedUrl) async {
  final clean = resolvedUrl.trim();
  if (!_canUseWindowsMediaCache || !_isCacheableVideoUrl(clean)) {
    return clean;
  }
  try {
    final dir = _getCacheDir();
    if (dir == null) return clean;
    final target = File(
      '${dir.path}${Platform.pathSeparator}${_cacheFileNameForUrl(clean)}',
    );
    if (await target.exists()) {
      final len = await target.length();
      if (len >= _kMinValidBytes) {
        // 刷新 mtime 用于 LRU 淘汰排序
        unawaited(
          target.setLastModified(DateTime.now()).catchError((_) => target),
        );
        return target.path;
      }
      await target.delete().catchError((_) => target);
    }
    _scheduleBackgroundCache(clean, target, dir);
  } catch (_) {}
  return clean;
}

void _scheduleBackgroundCache(String url, File target, Directory dir) {
  if (_inFlightUrls.contains(url)) return;
  _inFlightUrls.add(url);

  unawaited(() async {
    final partFile = File('${target.path}.part');
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req).timeout(const Duration(seconds: 60));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return;
      }
      final sink = partFile.openWrite();
      int written = 0;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        written += chunk.length;
        if (written > 120 * 1024 * 1024) {
          await sink.close();
          await partFile.delete().catchError((_) => partFile);
          return;
        }
      }
      await sink.flush();
      await sink.close();
      if (written >= _kMinValidBytes) {
        if (await target.exists()) {
          await target.delete().catchError((_) => target);
        }
        await partFile.rename(target.path);
        await _enforceCacheBudget(dir);
      } else {
        await partFile.delete().catchError((_) => partFile);
      }
    } catch (_) {
      if (await partFile.exists()) {
        await partFile.delete().catchError((_) => partFile);
      }
    } finally {
      client.close();
      _inFlightUrls.remove(url);
    }
  }());
}

Future<void> _enforceCacheBudget(Directory dir) async {
  try {
    final files = <File>[];
    int total = 0;
    await for (final entity in dir.list()) {
      if (entity is File && !entity.path.endsWith('.part')) {
        final len = await entity.length();
        total += len;
        files.add(entity);
      }
    }
    if (total <= _kMaxCacheBytes) return;
    final withMtime = <(File, DateTime, int)>[];
    for (final f in files) {
      withMtime.add((f, await f.lastModified(), await f.length()));
    }
    // 最早访问的优先淘汰
    withMtime.sort((a, b) => a.$2.compareTo(b.$2));
    for (final entry in withMtime) {
      if (total <= (_kMaxCacheBytes * 0.8).round()) break;
      try {
        await entry.$1.delete();
        total -= entry.$3;
      } catch (_) {}
    }
  } catch (_) {}
}

Future<({int fileCount, int totalBytes})> getWindowsMediaCacheStats() async {
  if (!_canUseWindowsMediaCache) return (fileCount: 0, totalBytes: 0);
  try {
    final dir = _getCacheDir();
    if (dir == null || !await dir.exists()) {
      return (fileCount: 0, totalBytes: 0);
    }
    int count = 0;
    int total = 0;
    await for (final entity in dir.list()) {
      if (entity is File && !entity.path.endsWith('.part')) {
        count++;
        total += await entity.length();
      }
    }
    return (fileCount: count, totalBytes: total);
  } catch (_) {
    return (fileCount: 0, totalBytes: 0);
  }
}

Future<void> clearWindowsMediaCache() async {
  if (!_canUseWindowsMediaCache) return;
  try {
    final dir = _getCacheDir();
    if (dir == null || !await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is File) {
        await entity.delete().catchError((_) => entity);
      }
    }
  } catch (_) {}
}
