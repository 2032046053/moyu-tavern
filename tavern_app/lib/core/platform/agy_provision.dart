import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Antigravity CLI (`agy`) 按需下载与登录辅助。
///
/// 用户首次选择「Gemini 订阅」时，客户端从官方 manifest 下载 agy 到
/// `%LOCALAPPDATA%\\agy\\bin\\agy.exe`（与官方安装脚本一致的位置），
/// 后续直接驱动 `agy login` 弹系统浏览器完成 Google 授权。
const String _manifestBase =
    'https://antigravity-cli-auto-updater-974169037036.us-central1.run.app';
const String _manifestPath = '/manifests/windows_amd64.json';

/// 官方安装位置（`%LOCALAPPDATA%\\agy\\bin\\agy.exe`）
String agyInstallPath() {
  final local = Platform.environment['LOCALAPPDATA'] ?? '';
  if (local.isEmpty) {
    return '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}agy${Platform.pathSeparator}agy.exe';
  }
  return '$local${Platform.pathSeparator}agy${Platform.pathSeparator}bin${Platform.pathSeparator}agy.exe';
}

/// 解析本地已安装的 agy 可执行文件实际路径（优先官方默认位置，其次 PATH 中的可执行文件）
Future<String?> resolveAgyExecutable() async {
  try {
    final defaultPath = agyInstallPath();
    if (await File(defaultPath).exists()) return defaultPath;
    final which = await Process.run('where', ['agy']);
    if (which.exitCode == 0) {
      final candidates = (which.stdout as String)
          .split(RegExp(r'\r?\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      for (final path in candidates) {
        if (path.toLowerCase().endsWith('.exe') && await File(path).exists()) {
          return path;
        }
      }
      for (final path in candidates) {
        if (await File(path).exists()) return path;
      }
    }
  } catch (_) {}
  return null;
}

/// 是否已存在本地 agy 可执行文件
Future<bool> isAgyInstalled() async => (await resolveAgyExecutable()) != null;

bool _needsWindowsShell(String exe) {
  final lower = exe.toLowerCase();
  return lower.endsWith('.cmd') || lower.endsWith('.bat');
}

class AgyManifest {
  const AgyManifest({
    required this.version,
    required this.url,
    required this.sha512,
  });
  final String version;
  final String url;
  final String sha512;

  static AgyManifest? parse(Map<String, dynamic> json) {
    final version = json['version'];
    final url = json['url'];
    final sha512 = json['sha512'];
    if (version is! String || url is! String || sha512 is! String) return null;
    if (url.isEmpty || sha512.isEmpty) return null;
    return AgyManifest(version: version, url: url, sha512: sha512);
  }
}

/// 拉取官方 manifest（version / url / sha512）
Future<AgyManifest?> fetchAgyManifest() async {
  try {
    final resp = await http
        .get(Uri.parse('$_manifestBase$_manifestPath'))
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) return null;
    final data = jsonDecode(utf8.decode(resp.bodyBytes));
    if (data is! Map<String, dynamic>) return null;
    return AgyManifest.parse(data);
  } catch (_) {
    return null;
  }
}

/// 下载并校验 agy 到本地；返回是否成功。
Future<bool> downloadAgy({
  required void Function(int downloaded, int total) onProgress,
}) async {
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return false;
  }
  final manifest = await fetchAgyManifest();
  if (manifest == null) return false;

  final target = File(agyInstallPath());
  await target.parent.create(recursive: true);

  final part = File('${target.path}.part');
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(manifest.url));
    final resp = await client.send(req).timeout(const Duration(seconds: 30));
    if (resp.statusCode < 200 || resp.statusCode >= 300) return false;
    final total = resp.contentLength ?? 0;
    final sink = part.openWrite();
    int downloaded = 0;
    await for (final chunk in resp.stream) {
      sink.add(chunk);
      downloaded += chunk.length;
      onProgress(downloaded, total);
    }
    await sink.flush();
    await sink.close();

    final bytes = await part.readAsBytes();
    final digest = sha512.convert(bytes).toString();
    if (digest.toLowerCase() != manifest.sha512.toLowerCase()) {
      await part.delete().catchError((_) => part);
      return false;
    }
    if (await target.exists()) {
      await target.delete().catchError((_) => target);
    }
    await part.rename(target.path);
    return true;
  } catch (_) {
    if (await part.exists()) {
      await part.delete().catchError((_) => part);
    }
    return false;
  } finally {
    client.close();
  }
}

/// 驱动 `agy login`（弹系统浏览器完成 Google 授权）。
/// 返回 stdout/stderr 摘要，供上层提示。
Future<String> agyLogin({String? executable}) async {
  final exe = executable ?? await resolveAgyExecutable() ?? 'agy';
  final proc = await Process.start(
    exe,
    ['login'],
    runInShell: _needsWindowsShell(exe),
  );
  final outFuture = proc.stdout.transform(utf8.decoder).join();
  final errFuture = proc.stderr.transform(utf8.decoder).join();
  await proc.exitCode;
  final out = await outFuture;
  final err = await errFuture;
  return '$out\n$err'.trim();
}

/// 查询 `agy login --status`；返回 (是否已登录, 账号信息)。
Future<(bool, String)> agyLoginStatus({String? executable}) async {
  final exe = executable ?? await resolveAgyExecutable() ?? 'agy';
  try {
    final proc = await Process.run(
      exe,
      ['login', '--status'],
      runInShell: _needsWindowsShell(exe),
    );
    return (proc.exitCode == 0, (proc.stdout as String).trim());
  } catch (_) {
    return (false, '');
  }
}
