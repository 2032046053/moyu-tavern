import 'dart:io' show Directory, File, Platform, Process, ProcessStartMode, exit;
import 'package:http/http.dart' as http;

Future<String?> downloadWindowsInstallerToTemp({
  required String url,
  required int build,
  required int expectedSize,
  required void Function(int downloaded, int total, int bytesPerSec) onProgress,
}) async {
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }
  final target = File(
    '${Directory.systemTemp.path}${Platform.pathSeparator}MoyuTavern-Setup-win64-b$build.exe',
  );
  if (await target.exists() && expectedSize > 0) {
    final len = await target.length();
    if (len == expectedSize) {
      onProgress(len, len, 0);
      return target.path;
    }
    await target.delete().catchError((_) => target);
  }

  final part = File('${target.path}.part');
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(url));
    final resp = await client.send(req).timeout(const Duration(seconds: 30));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      return null;
    }
    final total = expectedSize > 0
        ? expectedSize
        : (resp.contentLength ?? 0);
    final sink = part.openWrite();
    int downloaded = 0;
    int lastBytes = 0;
    var lastTick = DateTime.now();

    await for (final chunk in resp.stream) {
      sink.add(chunk);
      downloaded += chunk.length;
      final now = DateTime.now();
      final elapsedMs = now.difference(lastTick).inMilliseconds;
      if (elapsedMs >= 300) {
        final bps = ((downloaded - lastBytes) * 1000 / elapsedMs).round();
        lastBytes = downloaded;
        lastTick = now;
        onProgress(downloaded, total, bps);
      }
    }
    await sink.flush();
    await sink.close();

    if (expectedSize > 0 && downloaded != expectedSize) {
      await part.delete().catchError((_) => part);
      return null;
    }
    if (await target.exists()) {
      await target.delete().catchError((_) => target);
    }
    await part.rename(target.path);
    onProgress(downloaded, total > 0 ? total : downloaded, 0);
    return target.path;
  } catch (_) {
    if (await part.exists()) {
      await part.delete().catchError((_) => part);
    }
    return null;
  } finally {
    client.close();
  }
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
