import 'dart:async';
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
    final which = await Process.run('where', ['agy']).timeout(const Duration(seconds: 10));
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

/// 同一次授权的所有命令一起取消。超时也要终止进程，不能只放弃等待。
class AgyCommands {
  final _running = <Process>{};
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    for (final process in _running) {
      process.kill();
    }
  }

  Future<ProcessResult> run(
    String exe,
    List<String> arguments, {
    Duration timeout = const Duration(minutes: 1),
  }) async {
    Process? started;
    var expired = false;
    Future<ProcessResult> execute() async {
      if (_cancelled) throw const ProcessException('agy', [], '已取消授权');
      final proc = await Process.start(exe, arguments, runInShell: _needsWindowsShell(exe));
      started = proc;
      if (_cancelled || expired) {
        proc.kill();
        throw const ProcessException('agy', [], '已取消授权');
      }
      _running.add(proc);
      try {
        const decoder = Utf8Decoder(allowMalformed: true);
        final output = await Future.wait<Object>([
          proc.exitCode,
          proc.stdout.transform(decoder).join(),
          proc.stderr.transform(decoder).join(),
        ], eagerError: true);
        return ProcessResult(proc.pid, output[0] as int, output[1], output[2]);
      } finally {
        _running.remove(proc);
        proc.kill();
      }
    }

    return execute().timeout(timeout, onTimeout: () {
      expired = true;
      started?.kill();
      throw TimeoutException('agy ${arguments.first} 超时，请重试', timeout);
    });
  }
}

Future<String> agyLogin({String? executable, AgyCommands? commands}) async {
  final exe = executable ?? await resolveAgyExecutable() ?? 'agy';
  final result = await (commands ?? AgyCommands()).run(
    exe, const ['login'], timeout: const Duration(minutes: 5),
  );
  return '${result.stdout}\n${result.stderr}'.trim();
}

Future<(bool, String)> agyLoginStatus({String? executable, AgyCommands? commands}) async {
  final exe = executable ?? await resolveAgyExecutable() ?? 'agy';
  final result = await (commands ?? AgyCommands()).run(
    exe, const ['login', '--status'], timeout: const Duration(seconds: 20),
  );
  return (result.exitCode == 0, (result.stdout as String).trim());
}
