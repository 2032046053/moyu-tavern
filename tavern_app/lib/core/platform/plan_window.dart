import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../network/tavern_api_client.dart';
import 'desktop_window_helper.dart';
import 'agy_provision.dart';

bool get supportsPlan => Platform.isWindows;
Process? _chatGptWindow;
Process? _geminiWindow;

/// 解析本机订阅子进程可执行路径（PyInstaller --onedir 产物各自位于独立同名目录）
String resolvePlanWorkerExecutablePath(
  String appDirPath, {
  required bool isGemini,
}) {
  final sep = Platform.pathSeparator;
  final cleanDir = appDirPath.endsWith(sep)
      ? appDirPath.substring(0, appDirPath.length - 1)
      : appDirPath;
  final exeName = isGemini ? 'MoyuGemini' : 'MoyuPlan';
  return '$cleanDir$sep$exeName$sep$exeName.exe';
}

Future<void> openPlanWindow({bool gemini = false}) async {
  if (gemini ? _geminiWindow != null : _chatGptWindow != null) return;
  final arg = gemini ? '--moyu-gemini-plan' : '--moyu-plan';
  final window = await Process.start(Platform.resolvedExecutable, [arg],
      workingDirectory: File(Platform.resolvedExecutable).parent.path,
      mode: ProcessStartMode.detachedWithStdio);
  if (gemini) {
    _geminiWindow = window;
  } else {
    _chatGptWindow = window;
  }
  unawaited(window.stderr.drain<void>());
  unawaited(window.stdout.drain<void>().whenComplete(() {
    if (gemini) {
      if (_geminiWindow == window) _geminiWindow = null;
    } else {
      if (_chatGptWindow == window) _chatGptWindow = null;
    }
  }));
}

bool startPlanWindow(List<String> args, Widget app) {
  if (!supportsPlan) return false;
  final isGemini = args.contains('--moyu-gemini-plan');
  final isChatGpt = args.contains('--moyu-plan');
  if (!isGemini && !isChatGpt) return false;
  SharedPreferences.setPrefix(
      isGemini ? 'flutter.localGemini.' : 'flutter.localPlan.');
  runApp(_PlanWindow(app, isGemini: isGemini));
  return true;
}

class _PlanWindow extends StatefulWidget {
  const _PlanWindow(this.app, {required this.isGemini});
  final Widget app;
  final bool isGemini;
  @override
  State<_PlanWindow> createState() => _PlanWindowState();
}

class _PlanWindowState extends State<_PlanWindow> {
  Process? worker;
  List<String> models = [];
  Map<String, dynamic>? quota;
  String? error;
  bool ready = false;
  String status = '请在浏览器中登录并允许使用套餐额度';

  String get _exeName => widget.isGemini ? 'MoyuGemini' : 'MoyuPlan';

  @override
  void initState() {
    super.initState();
    unawaited(connect());
  }

  void stop() {
    worker?.kill();
    worker = null;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }

  Future<void> connect() async {
    setState(() {
      error = null;
      models = [];
      quota = null;
      status = widget.isGemini
          ? '正在连接反重力 CLI（agy）并读取 Gemini 订阅额度…'
          : '请在浏览器中登录 ChatGPT 并允许使用套餐额度';
    });
    try {
      Map<String, String>? workerEnv;
      // Gemini 通道：按需下载 agy CLI，并在未登录时自动拉起浏览器授权
      if (widget.isGemini) {
        var agyExe = await resolveAgyExecutable();
        if (agyExe == null) {
          if (!mounted) return;
          setState(() {
            status = '正在下载反重力 CLI（agy），请稍候…';
          });
          final ok = await downloadAgy(onProgress: (d, t) {
            if (mounted && t > 0) {
              setState(() {
                status = '正在下载反重力 CLI（agy）… ${(d * 100 / t).toStringAsFixed(0)}%';
              });
            }
          });
          agyExe = ok ? await resolveAgyExecutable() : null;
          if (!ok || agyExe == null) {
            if (mounted) {
              setState(() {
                error = '反重力 CLI（agy）下载失败，请检查网络或代理后重试';
              });
            }
            return;
          }
        }
        if (!mounted) return;
        setState(() {
          status = '正在检查反重力 CLI（agy）登录状态…';
        });
        final (signedIn, _) = await agyLoginStatus(executable: agyExe);
        if (!signedIn) {
          if (!mounted) return;
          setState(() {
            status = '正在打开浏览器登录 Google / Antigravity 账号，请在浏览器中完成授权…';
          });
          final loginSummary = await agyLogin(executable: agyExe);
          final (signedInAfter, _) = await agyLoginStatus(executable: agyExe);
          if (!signedInAfter) {
            if (mounted) {
              setState(() {
                error = loginSummary.isNotEmpty
                    ? '反重力 CLI（agy）尚未完成登录：$loginSummary'
                    : '尚未完成反重力 CLI（agy）登录，请点击「重新授权」并在浏览器完成登录';
              });
            }
            return;
          }
        }
        workerEnv = {'MOYU_AGY_BIN': agyExe};
        if (!mounted) return;
        setState(() {
          status = '正在启动本机 Gemini 服务并读取订阅额度…';
        });
      }
      final dir = File(Platform.resolvedExecutable).parent;
      final exePath =
          resolvePlanWorkerExecutablePath(dir.path, isGemini: widget.isGemini);
      if (!await File(exePath).exists()) {
        if (mounted) {
          setState(() {
            error = '未找到本机服务组件（$_exeName.exe），请重新安装最新版 Windows 客户端';
          });
        }
        return;
      }
      final child = await Process.start(
        exePath,
        const [],
        workingDirectory: File(exePath).parent.path,
        environment: workerEnv,
      );
      if (!mounted) {
        child.kill();
        return;
      }
      worker = child;
      unawaited(child.stderr.drain<void>());
      await for (final line in child.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
        if (!mounted || child != worker) return;
        Map<String, dynamic> event;
        try {
          event = jsonDecode(line) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        if (event.containsKey('error')) {
          final msg = event['error']?.toString() ?? '连接失败';
          final reason = event['reason']?.toString().trim() ?? '';
          setState(() => error = reason.isNotEmpty ? '$msg（$reason）' : msg);
          stop();
          return;
        }
        if (event.containsKey('models')) {
          final parsedModels = List<String>.from(event['models'] as List);
          if (parsedModels.isEmpty) {
            setState(() => error = '未获取到可用模型列表，请检查登录状态、网络和订阅额度后重试');
            stop();
            return;
          }
          setState(() {
            models = parsedModels;
            status = '选择本次对话使用的模型';
          });
        }
        if (event['usage'] is Map) {
          setState(() {
            quota = (event['usage'] as Map).cast<String, dynamic>();
          });
        }
        if (event['port'] is int && event['ticket'] is String) {
          final model = event['model'] as String;
          if (widget.isGemini) {
            TavernApiClient.instance.startLocalGeminiPlan(
                event['port'] as int, event['ticket'] as String, model, quota);
          } else {
            TavernApiClient.instance.startLocalPlan(
                event['port'] as int, event['ticket'] as String, model);
          }
          setState(() => ready = true);
        }
      }
      if (worker != child) return;
    } catch (_) {
      stop();
    }
    if (mounted) {
      setState(() {
        ready = false;
        models = [];
        error = widget.isGemini
            ? '本机 Gemini 服务未启动或连接已断开，请确认已安装并登录 agy 后重试'
            : '本机服务未启动或连接已断开，请重试或重新安装完整客户端';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ready) return widget.app;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xff685495), brightness: Brightness.dark),
      home: Scaffold(body: Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: SizedBox(width: 400, child: Column(children: [
          Text(widget.isGemini ? 'Gemini 订阅酒馆' : '本机酒馆', style: const TextStyle(fontSize: 24)),
          const SizedBox(height: 16),
          Text(error ?? status, textAlign: TextAlign.center),
          const SizedBox(height: 20),
          if (error != null)
            FilledButton(onPressed: connect, child: const Text('重新授权'))
          else if (models.isEmpty)
            const LinearProgressIndicator()
          else for (var i = 0; i < models.length; i++)
            ListTile(title: Text(models[i]), trailing: const Icon(Icons.chevron_right),
              onTap: () {
                if (models.isEmpty) return;
                worker?.stdin.writeln(i);
                unawaited(worker?.stdin.flush() ?? Future<void>.value());
                setState(() {
                  models = [];
                  status = '正在打开订阅酒馆';
                });
              }),
          const SizedBox(height: 16),
          TextButton(onPressed: () { stop(); closeDesktopWindow(); }, child: const Text('取消并关闭')),
        ])),
      ))),
    );
  }
}
