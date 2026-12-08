import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

final updateNavigatorKey = GlobalKey<NavigatorState>();
bool get supportsApkUpdate =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

class ApkRelease {
  const ApkRelease(this.build, this.size, this.hash);
  final int build;
  final int size;
  final String hash;

  static ApkRelease parse(Map<String, dynamic> release) {
    final match =
        RegExp(r'\(Build #(\d+)\)$').firstMatch(release['name'] as String);
    if (release['tag_name'] != 'latest' ||
        release['draft'] != false ||
        match == null) {
      throw const FormatException();
    }
    final asset = (release['assets'] as List).whereType<Map>().singleWhere(
          (a) =>
              a['name'] == 'moyu-tavern-latest.apk' && a['state'] == 'uploaded',
        );
    final digest = asset['digest'];
    final size = asset['size'];
    if (size is! int ||
        size <= 0 ||
        digest is! String ||
        !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException();
    }
    return ApkRelease(int.parse(match.group(1)!), size, digest.substring(7));
  }
}

const _channel = MethodChannel('icu.moyubooks.tavern/update');
bool _checking = false;
int? _promptedBuild;
DateTime? _lastCheck;

Future<void> checkApkUpdate({bool manual = false}) async {
  if (!supportsApkUpdate || _checking) return;
  final now = DateTime.now();
  if (!manual &&
      _lastCheck != null &&
      now.difference(_lastCheck!) < const Duration(hours: 1)) {
    return;
  }
  _checking = true;
  try {
    final installed = await _channel.invokeMethod<int>('installedBuild');
    if (installed == null) throw const FormatException();
    final response = await http
        .get(Uri.https('api.github.com',
            '/repos/2032046053/moyu-tavern/releases/tags/latest'))
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) throw const FormatException();
    final release = ApkRelease.parse(
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>);
    final context = updateNavigatorKey.currentState?.overlay?.context;
    if (context == null || !context.mounted) return;
    _lastCheck = now;
    if (release.build <= installed) {
      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('当前已是最新版本（Build #$installed）')),
        );
      }
      return;
    }
    if (!manual && _promptedBuild == release.build) return;
    _promptedBuild = release.build;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _UpdateDialog(installed, release),
    );
  } catch (_) {
    final context = updateNavigatorKey.currentState?.overlay?.context;
    if (manual && context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('暂时无法获取更新，请稍后重试。')),
      );
    }
  } finally {
    _checking = false;
  }
}

class UpdateObserver extends StatefulWidget {
  const UpdateObserver({super.key, required this.child});
  final Widget child;
  @override
  State<UpdateObserver> createState() => _UpdateObserverState();
}

class _UpdateObserverState extends State<UpdateObserver>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) checkApkUpdate();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) checkApkUpdate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog(this.installed, this.release);
  final int installed;
  final ApkRelease release;
  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool busy = false;
  bool downloaded = false;
  String? message;

  Future<void> update() async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final release = widget.release;
      if (!downloaded) {
        await _channel.invokeMethod<void>('download', {
          'build': release.build,
          'size': release.size,
          'hash': release.hash,
        });
        if (!mounted) return;
        setState(() => downloaded = true);
      }
      final opened = await _channel.invokeMethod<bool>('install');
      if (!mounted) return;
      if (opened == true) {
        Navigator.pop(context);
      } else {
        setState(() => message = '请在系统设置中允许墨屿酒馆安装应用，返回后点「继续安装」。');
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => message = e.message ?? '更新失败，请重试。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = widget.release;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text('发现新版本 · Build #${release.build}'),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '当前 Build #${widget.installed}，安装包 ${(release.size / 1048576).toStringAsFixed(1)} MiB。'),
              if (busy) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
                Text(downloaded ? '正在打开系统安装程序…' : '正在下载并校验安装包…')
              ],
              if (message != null) Text(message!),
            ]),
        actions: [
          TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: const Text('稍后')),
          FilledButton(
              onPressed: busy ? null : update,
              child: Text(downloaded ? '继续安装' : '下载并安装')),
        ],
      ),
    );
  }
}
