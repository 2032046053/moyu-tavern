import 'dart:async';
import 'dart:io'
    show Directory, File, FileMode, Platform, Process, ProcessStartMode, exit;
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Windows 更新包下载结果（携带已保留断点字节，失败/暂停绝不丢失已下载进度）
class WindowsDownloadOutcome {
  const WindowsDownloadOutcome({
    this.savedPath,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.resumable = false,
    this.cancelled = false,
    this.errorMessage,
  });

  final String? savedPath;
  final int downloadedBytes;
  final int totalBytes;
  final bool resumable;
  final bool cancelled;
  final String? errorMessage;

  bool get isSuccess => savedPath != null && savedPath!.isNotEmpty;
}

/// 取消令牌：取消时立即中止底层连接并保留 `.part` 断点分片供下次续传
class WindowsDownloadCancelToken {
  bool _cancelled = false;
  void Function()? _abortActiveClient;

  bool get isCancelled => _cancelled;

  void attachAbort(void Function()? abort) {
    _abortActiveClient = abort;
    if (_cancelled) {
      abort?.call();
    }
  }

  void cancel() {
    _cancelled = true;
    try {
      _abortActiveClient?.call();
    } catch (_) {}
  }
}

final RegExp _contentRangeRe =
    RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)', caseSensitive: false);

bool _isValidContentRange(
  String? header, {
  required int expectedStart,
  required int expectedTotal,
}) {
  if (header == null || header.trim().isEmpty) return false;
  final match = _contentRangeRe.firstMatch(header.trim());
  if (match == null) return false;
  final start = int.tryParse(match.group(1) ?? '');
  final totalRaw = match.group(3) ?? '';
  if (start != expectedStart) return false;
  if (totalRaw != '*' && expectedTotal > 0) {
    final total = int.tryParse(totalRaw);
    if (total != expectedTotal) return false;
  }
  return true;
}

Future<bool> _verifyFileSha256(File file, String expectedSha256) async {
  final targetHash = expectedSha256.trim().toLowerCase();
  if (targetHash.isEmpty) return true;
  if (!await file.exists()) return false;
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString().toLowerCase() == targetHash;
}

File _resolveWindowsInstallerTarget({
  required int build,
  required String expectedSha256,
  Directory? directory,
}) {
  final dir = directory ?? Directory.systemTemp;
  final cleanHash = expectedSha256.trim().toLowerCase();
  final suffix = cleanHash.length >= 12 ? '-${cleanHash.substring(0, 12)}' : '';
  return File(
    '${dir.path}${Platform.pathSeparator}MoyuTavern-Setup-win64-b$build$suffix.exe',
  );
}

Future<void> _pruneStaleInstallerParts(
  Directory dir, {
  required String keepPartName,
  required String keepExeName,
}) async {
  try {
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : '';
      if (name.isEmpty || name == keepPartName || name == keepExeName) continue;
      if (name.startsWith('MoyuTavern-Setup-win64-b') &&
          name.endsWith('.exe.part')) {
        await entity.delete().catchError((_) => entity);
      }
    }
  } catch (_) {}
}

/// 查询当前版本在本地已缓存的可续传字节数（若已完成校验则返回 expectedSize）
Future<int> getPartialWindowsInstallerBytes({
  required int build,
  required int expectedSize,
  String expectedSha256 = '',
}) async {
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return 0;
  }
  if (build <= 0 || expectedSize <= 0) return 0;
  final target = _resolveWindowsInstallerTarget(
    build: build,
    expectedSha256: expectedSha256,
  );
  try {
    if (await target.exists() && await target.length() == expectedSize) {
      if (await _verifyFileSha256(target, expectedSha256)) {
        return expectedSize;
      }
    }
    final part = File('${target.path}.part');
    if (await part.exists()) {
      final len = await part.length();
      if (len > 0 && len < expectedSize) return len;
    }
  } catch (_) {}
  return 0;
}

/// 查询当前版本在本地已完整下载并通过 SHA-256 校验的安装包路径（存在即可跳过下载秒装）
Future<String?> getCachedReadyWindowsInstallerPath({
  required int build,
  required int expectedSize,
  String expectedSha256 = '',
}) async {
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }
  if (build <= 0 || expectedSize <= 0) return null;
  final target = _resolveWindowsInstallerTarget(
    build: build,
    expectedSha256: expectedSha256,
  );
  try {
    if (await target.exists() && await target.length() == expectedSize) {
      if (await _verifyFileSha256(target, expectedSha256)) {
        return target.path;
      }
    }
  } catch (_) {}
  return null;
}

/// 核心通用 HTTP Range 断点续传引擎（支持多镜像接力、弱网自动重连退避、SHA-256 完整校验与跨平台单测）
Future<WindowsDownloadOutcome> downloadFileWithResume({
  required List<String> urls,
  required File targetFile,
  required int expectedSize,
  String expectedSha256 = '',
  required void Function(int downloaded, int total, int bytesPerSec) onProgress,
  void Function(int attempt, int maxRetries, int downloaded, int total)?
      onRetry,
  void Function()? onVerifying,
  WindowsDownloadCancelToken? cancelToken,
  http.Client Function()? httpClientFactory,
  List<Duration> retryDelays = const [
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2500),
    Duration(milliseconds: 4500),
    Duration(milliseconds: 7000),
  ],
  Duration requestTimeout = const Duration(seconds: 30),
  Duration chunkTimeout = const Duration(seconds: 30),
}) async {
  final cleanUrls =
      urls.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (cleanUrls.isEmpty) {
    return const WindowsDownloadOutcome(errorMessage: '缺少有效下载地址');
  }

  await targetFile.parent.create(recursive: true);

  // 1. 若完整安装包已在本地且通过大小 + SHA-256 校验，直接秒速复用
  if (await targetFile.exists()) {
    final len = await targetFile.length();
    final sizeOk = expectedSize <= 0 || len == expectedSize;
    if (sizeOk && await _verifyFileSha256(targetFile, expectedSha256)) {
      onProgress(len, expectedSize > 0 ? expectedSize : len, 0);
      return WindowsDownloadOutcome(
        savedPath: targetFile.path,
        downloadedBytes: len,
        totalBytes: expectedSize > 0 ? expectedSize : len,
      );
    }
    await targetFile.delete().catchError((_) => targetFile);
  }

  final part = File('${targetFile.path}.part');
  final targetName = targetFile.uri.pathSegments.isNotEmpty
      ? targetFile.uri.pathSegments.last
      : '';
  await _pruneStaleInstallerParts(
    targetFile.parent,
    keepPartName: '$targetName.part',
    keepExeName: targetName,
  );

  final maxRetriesPerSource = retryDelays.length;
  final createClient = httpClientFactory ?? http.Client.new;
  var integrityRetries = 0;

  while (true) {
    if (cancelToken?.isCancelled == true) {
      final saved = await part.exists() ? await part.length() : 0;
      return WindowsDownloadOutcome(
        downloadedBytes: saved,
        totalBytes: expectedSize,
        resumable: saved > 0 && (expectedSize <= 0 || saved < expectedSize),
        cancelled: true,
        errorMessage: '已暂停下载',
      );
    }

    var existing = await part.exists() ? await part.length() : 0;
    if (expectedSize > 0 && existing > expectedSize) {
      await part.delete().catchError((_) => part);
      existing = 0;
    }
    var knownTotal = expectedSize;
    var smoothedSpeed = 0.0;
    String? lastError;

    // 2. 逐个下载源执行 HTTP Range 断点续传；主链中断自动保留 .part 切备用链继续接力
    for (var urlIdx = 0; urlIdx < cleanUrls.length; urlIdx++) {
      if (knownTotal > 0 && existing >= knownTotal) break;
      final url = cleanUrls[urlIdx];
      var consecutiveFailures = 0;
      var totalAttemptsOnSource = 0;
      const maxSourceAttempts = 12;

      while (knownTotal <= 0 || existing < knownTotal) {
        if (cancelToken?.isCancelled == true) {
          final saved = await part.exists() ? await part.length() : 0;
          return WindowsDownloadOutcome(
            downloadedBytes: saved,
            totalBytes: knownTotal,
            resumable: saved > 0 && (knownTotal <= 0 || saved < knownTotal),
            cancelled: true,
            errorMessage: '已暂停下载',
          );
        }

        totalAttemptsOnSource++;
        if (totalAttemptsOnSource > maxSourceAttempts) break;

        final beforeAttempt = existing;
        final client = createClient();
        cancelToken?.attachAbort(client.close);
        IOSinkHolder? sinkHolder;
        var completedWithoutKnownSize = false;

        try {
          final req = http.Request('GET', Uri.parse(url));
          req.headers['Accept-Encoding'] = 'identity';
          if (existing > 0) {
            req.headers['Range'] = 'bytes=$existing-';
          }
          final resp = await client.send(req).timeout(requestTimeout);
          final code = resp.statusCode;

          FileMode writeMode;
          if (existing > 0 && code == 206) {
            final cr = resp.headers['content-range'];
            if (!_isValidContentRange(
              cr,
              expectedStart: existing,
              expectedTotal: knownTotal,
            )) {
              throw StateError('服务端 Content-Range 不匹配: $cr');
            }
            if (knownTotal <= 0 && resp.contentLength != null) {
              knownTotal = existing + resp.contentLength!;
            }
            writeMode = FileMode.append;
          } else if (code == 200) {
            // 对端不支持 Range 返回全量 200 时从 0 覆写，绝不错位拼接
            existing = 0;
            if (knownTotal <= 0 && resp.contentLength != null) {
              knownTotal = resp.contentLength!;
            }
            writeMode = FileMode.write;
          } else if (existing > 0 && code == 416) {
            if (knownTotal > 0 && existing == knownTotal) {
              break;
            }
            await part.delete().catchError((_) => part);
            existing = 0;
            continue;
          } else if (code >= 400 && code < 500 && code != 408 && code != 429) {
            lastError = '下载地址返回 HTTP $code';
            break; // 切换下一个镜像源
          } else {
            throw StateError('HTTP $code');
          }

          onProgress(existing, knownTotal, smoothedSpeed.round());

          final sink = part.openWrite(mode: writeMode);
          sinkHolder = IOSinkHolder(sink);
          var lastBytes = existing;
          var lastTick = DateTime.now();

          await for (final chunk in resp.stream.timeout(chunkTimeout)) {
            if (cancelToken?.isCancelled == true) {
              throw _CancelledMarker();
            }
            if (chunk.isEmpty) continue;
            sink.add(chunk);
            existing += chunk.length;
            if (knownTotal > 0 && existing > knownTotal) {
              await sinkHolder.closeSafely();
              await part.delete().catchError((_) => part);
              existing = 0;
              throw StateError('下载数据超出预期大小');
            }
            final now = DateTime.now();
            final elapsedMs = now.difference(lastTick).inMilliseconds;
            if (elapsedMs >= 300) {
              final instant = (existing - lastBytes) * 1000.0 / elapsedMs;
              smoothedSpeed = smoothedSpeed <= 0
                  ? instant
                  : (smoothedSpeed * 0.62 + instant * 0.38);
              lastBytes = existing;
              lastTick = now;
              onProgress(existing, knownTotal, smoothedSpeed.round());
            }
          }
          await sinkHolder.closeSafely();

          if (knownTotal <= 0) {
            completedWithoutKnownSize = true;
            break;
          }
          if (existing < knownTotal) {
            // 连接提前关闭：已写入字节已 flush 到 .part，抛出以进入自动 Range 续传
            throw StateError('传输提前中断 ($existing/$knownTotal)');
          }
          break;
        } on _CancelledMarker {
          await sinkHolder?.closeSafely();
          final saved = await part.exists() ? await part.length() : 0;
          return WindowsDownloadOutcome(
            downloadedBytes: saved,
            totalBytes: knownTotal,
            resumable: saved > 0 && (knownTotal <= 0 || saved < knownTotal),
            cancelled: true,
            errorMessage: '已暂停下载',
          );
        } catch (e) {
          await sinkHolder?.closeSafely();
          if (cancelToken?.isCancelled == true) {
            final saved = await part.exists() ? await part.length() : 0;
            return WindowsDownloadOutcome(
              downloadedBytes: saved,
              totalBytes: knownTotal,
              resumable: saved > 0 && (knownTotal <= 0 || saved < knownTotal),
              cancelled: true,
              errorMessage: '已暂停下载',
            );
          }
          lastError = '$e';
          // 从磁盘精确对齐已保存的字节数，确保下次 Range 零错位
          existing = await part.exists() ? await part.length() : 0;
          if (knownTotal > 0 && existing > knownTotal) {
            await part.delete().catchError((_) => part);
            existing = 0;
          }
          if (existing > beforeAttempt) {
            // 本轮连接确实推进了下载字节，重置连续失败次数，允许弱网分片接力下完
            consecutiveFailures = 1;
          } else {
            consecutiveFailures++;
          }
          if (consecutiveFailures > maxRetriesPerSource ||
              totalAttemptsOnSource >= maxSourceAttempts) {
            break;
          }
          onRetry?.call(
            consecutiveFailures,
            maxRetriesPerSource,
            existing,
            knownTotal,
          );
          final wait = retryDelays[
              (consecutiveFailures - 1).clamp(0, retryDelays.length - 1)];
          if (wait > Duration.zero) {
            await Future<void>.delayed(wait);
          }
        } finally {
          cancelToken?.attachAbort(null);
          try {
            client.close();
          } catch (_) {}
        }

        if (completedWithoutKnownSize) break;
      }

      if (knownTotal <= 0 && existing > 0) break;
    }

    // 3. 检查是否全部接收完成；若仍未完成，保留 .part 供用户稍后一键续传
    final finalPartLen = await part.exists() ? await part.length() : 0;
    if ((knownTotal > 0 && finalPartLen != knownTotal) || finalPartLen <= 0) {
      final resumable =
          finalPartLen > 0 && (knownTotal <= 0 || finalPartLen < knownTotal);
      return WindowsDownloadOutcome(
        downloadedBytes: finalPartLen,
        totalBytes: knownTotal,
        resumable: resumable,
        errorMessage: resumable
            ? '传输中断（已保留进度，点击「继续下载」可从断点续传）'
            : (lastError ?? '安装包下载失败，请检查网络后重试'),
      );
    }

    // 4. 校验完整 SHA-256 摘要，通过后原子落盘为正式安装程序
    onVerifying?.call();
    if (await _verifyFileSha256(part, expectedSha256)) {
      if (await targetFile.exists()) {
        await targetFile.delete().catchError((_) => targetFile);
      }
      await part.rename(targetFile.path);
      final doneTotal = knownTotal > 0 ? knownTotal : finalPartLen;
      onProgress(doneTotal, doneTotal, 0);
      return WindowsDownloadOutcome(
        savedPath: targetFile.path,
        downloadedBytes: doneTotal,
        totalBytes: doneTotal,
      );
    }

    // 完整文件 SHA-256 异常（极罕见分片损坏）：清理坏分片并自动重新完整拉取一次
    await part.delete().catchError((_) => part);
    integrityRetries++;
    if (integrityRetries > 1) {
      return WindowsDownloadOutcome(
        downloadedBytes: 0,
        totalBytes: knownTotal,
        resumable: false,
        errorMessage: '安装包完整性校验失败，请重试下载',
      );
    }
  }
}

class _CancelledMarker implements Exception {}

class IOSinkHolder {
  IOSinkHolder(this._sink);
  final StreamSink<List<int>> _sink;
  bool _closed = false;

  Future<void> closeSafely() async {
    if (_closed) return;
    _closed = true;
    try {
      await _sink.close();
    } catch (_) {}
  }
}

Future<WindowsDownloadOutcome> downloadWindowsInstallerToTemp({
  required List<String> urls,
  required int build,
  required int expectedSize,
  String expectedSha256 = '',
  required void Function(int downloaded, int total, int bytesPerSec) onProgress,
  void Function(int attempt, int maxRetries, int downloaded, int total)?
      onRetry,
  void Function()? onVerifying,
  WindowsDownloadCancelToken? cancelToken,
}) async {
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return const WindowsDownloadOutcome(errorMessage: '当前环境不支持原生安装下载');
  }
  final target = _resolveWindowsInstallerTarget(
    build: build,
    expectedSha256: expectedSha256,
  );
  return downloadFileWithResume(
    urls: urls,
    targetFile: target,
    expectedSize: expectedSize,
    expectedSha256: expectedSha256,
    onProgress: onProgress,
    onRetry: onRetry,
    onVerifying: onVerifying,
    cancelToken: cancelToken,
  );
}

Future<bool> launchWindowsInstallerAndExit(String installerPath) async {
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return false;
  }
  final f = File(installerPath);
  if (!await f.exists()) return false;
  await Process.start(
    installerPath,
    const ['/CURRENTUSER', '/SILENT', '/CLOSEAPPLICATIONS', '/NORESTART'],
    mode: ProcessStartMode.detached,
  );
  // 尽快退出当前进程，释放 libmpv-2.dll / WebView2Loader.dll 等文件锁，避免非管理员覆盖写入报 Code 5
  Future<void>.delayed(const Duration(milliseconds: 80), () => exit(0));
  return true;
}
