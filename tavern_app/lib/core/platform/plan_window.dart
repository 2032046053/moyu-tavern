import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../network/tavern_api_client.dart';
import 'desktop_window_helper.dart';

bool get supportsPlan => Platform.isWindows;
Process? _window;

Future<void> openPlanWindow() async {
  if (_window != null) return;
  final window = await Process.start(Platform.resolvedExecutable, ['--moyu-plan'],
      workingDirectory: File(Platform.resolvedExecutable).parent.path,
      mode: ProcessStartMode.detachedWithStdio);
  _window = window;
  unawaited(window.stderr.drain<void>());
  unawaited(window.stdout.drain<void>().whenComplete(() => _window = null));
}

bool startPlanWindow(List<String> args, Widget app) {
  if (!supportsPlan || !args.contains('--moyu-plan')) return false;
  SharedPreferences.setPrefix('flutter.localPlan.');
  runApp(_PlanWindow(app));
  return true;
}

class _PlanWindow extends StatefulWidget {
  const _PlanWindow(this.app);
  final Widget app;
  @override
  State<_PlanWindow> createState() => _PlanWindowState();
}

class _PlanWindowState extends State<_PlanWindow> {
  Process? worker;
  List<String> models = [];
  String? error;
  bool ready = false;
  String status = '请在浏览器中登录 ChatGPT 并允许使用套餐额度';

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
      status = '请在浏览器中登录 ChatGPT 并允许使用套餐额度';
    });
    try {
      final dir = File(Platform.resolvedExecutable).parent;
      final child = await Process.start('${dir.path}/MoyuPlan/MoyuPlan.exe', []);
      if (!mounted) {
        child.kill();
        return;
      }
      worker = child;
      unawaited(child.stderr.drain<void>());
      await for (final line in child.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
        if (!mounted || child != worker) return;
        final event = jsonDecode(line) as Map<String, dynamic>;
        if (event.containsKey('error')) {
          setState(() => error = event['error'] as String);
          stop();
          return;
        }
        if (event.containsKey('models')) {
          setState(() {
            models = List<String>.from(event['models'] as List);
            status = '选择本次对话使用的模型';
          });
        } else if (event['port'] is int && event['ticket'] is String) {
          TavernApiClient.instance.startLocalPlan(event['port'] as int, event['ticket'] as String, event['model'] as String);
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
        error = '本机服务未启动或连接已断开，请重试或重新安装完整客户端';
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
          const Text('本机酒馆', style: TextStyle(fontSize: 24)),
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
                setState(() {
                  models = [];
                  status = '正在打开本机酒馆';
                });
              }),
          const SizedBox(height: 16),
          TextButton(onPressed: () { stop(); closeDesktopWindow(); }, child: const Text('取消并关闭')),
        ])),
      ))),
    );
  }
}
