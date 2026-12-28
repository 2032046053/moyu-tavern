import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'agy_provision.dart';
import 'local_subscription_types.dart';
import 'plan_window.dart';

bool get supportsLocalSubscription => Platform.isWindows;

class LocalSubscriptionManager {
  LocalSubscriptionManager._();
  static final LocalSubscriptionManager instance = LocalSubscriptionManager._();

  final ValueNotifier<LocalSubscriptionState> stateNotifier =
      ValueNotifier<LocalSubscriptionState>(
    const LocalSubscriptionState.disconnected(),
  );

  LocalSubscriptionState get state => stateNotifier.value;

  String? _agyExe;
  Process? _activeAgyProc;
  bool _activeAgyViaShell = false;
  bool _streamAborted = false;
  int _streamGeneration = 0;

  void _killAgyProcess(Process? proc, {bool viaShell = false}) {
    if (proc == null) return;
    final pid = proc.pid;
    try {
      proc.kill();
    } catch (_) {}
    if (Platform.isWindows && viaShell && pid > 0) {
      unawaited(
        Process.run('taskkill', ['/PID', '$pid', '/T', '/F'])
            .catchError((_) => ProcessResult(pid, 0, '', '')),
      );
    }
  }

  // ChatGPT 无窗口本机桥接状态（复用 MoyuPlan.exe --bridge）
  Process? _bridgeProc;
  int _bridgeGeneration = 0;
  int? _bridgePort;
  String? _bridgeTicket;
  http.Client? _activeBridgeHttp;

  bool get isChatGptBridgeReady =>
      _bridgeProc != null && _bridgePort != null && _bridgeTicket != null;

  void cancelPendingConnect() {
    if (!state.isChatGpt && _bridgeProc != null) {
      _stopChatGptBridge();
    }
  }

  bool _needsShell(String exe) {
    final lower = exe.toLowerCase();
    return lower.endsWith('.cmd') || lower.endsWith('.bat');
  }

  Directory _safeAgyWorkspace() {
    final local = Platform.environment['LOCALAPPDATA'] ?? '';
    final sep = Platform.pathSeparator;
    final dir = local.isNotEmpty
        ? Directory('$local${sep}MoyuTavern${sep}Gemini${sep}workspace')
        : Directory('${Directory.systemTemp.path}${sep}moyu-tavern-agy-workspace');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  void _stopChatGptBridge() {
    _bridgeGeneration++;
    _activeBridgeHttp?.close();
    _activeBridgeHttp = null;
    try {
      _bridgeProc?.stdin.close();
    } catch (_) {}
    _bridgeProc?.kill();
    _bridgeProc = null;
    _bridgePort = null;
    _bridgeTicket = null;
    // Keep routing local until the user explicitly switches away. Clearing the
    // catalog makes the subscription dialog start a fresh browser authorization.
    if (state.isChatGpt && state.models.isNotEmpty) {
      stateNotifier.value = state.copyWith(models: const []);
    }
  }

  Future<LocalConnectResult> connectGemini({
    required void Function(String status) onStatus,
  }) async {
    if (!Platform.isWindows) {
      throw const LocalSubscriptionException('本机 Gemini 订阅通道仅支持 Windows 桌面端');
    }

    onStatus('正在检测本机反重力 CLI（agy）…');
    var agyExe = await resolveAgyExecutable();
    if (agyExe == null) {
      onStatus('正在下载反重力 CLI（agy），请稍候…');
      final ok = await downloadAgy(onProgress: (d, t) {
        if (t > 0) {
          onStatus('正在下载反重力 CLI（agy）… ${(d * 100 / t).toStringAsFixed(0)}%');
        }
      });
      agyExe = ok ? await resolveAgyExecutable() : null;
      if (!ok || agyExe == null) {
        throw const LocalSubscriptionException(
          '反重力 CLI（agy）下载失败，请检查网络或代理后重试',
        );
      }
    }

    onStatus('正在检查反重力 CLI（agy）登录状态…');
    var (signedIn, accountInfo) = await agyLoginStatus(executable: agyExe);
    if (!signedIn) {
      onStatus('正在打开浏览器登录 Google / Antigravity 账号，请在浏览器中完成授权…');
      final loginSummary = await agyLogin(executable: agyExe);
      final after = await agyLoginStatus(executable: agyExe);
      signedIn = after.$1;
      accountInfo = after.$2;
      if (!signedIn) {
        throw LocalSubscriptionException(
          loginSummary.isNotEmpty
              ? '反重力 CLI（agy）尚未完成登录：$loginSummary'
              : '尚未完成反重力 CLI（agy）登录，请在浏览器完成登录后重试',
        );
      }
    }

    onStatus('正在读取可用模型与订阅剩余额度…');
    final useShell = _needsShell(agyExe);
    final results = await Future.wait<ProcessResult>([
      Process.run(agyExe, const ['models'], runInShell: useShell)
          .timeout(const Duration(seconds: 60)),
      Process.run(
        agyExe,
        const ['usage', '--output-format', 'json'],
        runInShell: useShell,
      ).timeout(const Duration(seconds: 60)),
    ]);

    final modelsRes = results[0];
    if (modelsRes.exitCode != 0) {
      final detail = (modelsRes.stderr as String).trim().isNotEmpty
          ? (modelsRes.stderr as String).trim()
          : (modelsRes.stdout as String).trim();
      throw LocalSubscriptionException(
        '读取 Gemini 模型列表失败${detail.isNotEmpty ? '：$detail' : ''}',
      );
    }
    final models = parseAgyModelsOutput(modelsRes.stdout as String);
    if (models.isEmpty) {
      throw const LocalSubscriptionException(
        '未获取到可用的 Gemini 订阅模型，请确认账号权限与网络状态后重试',
      );
    }

    Map<String, dynamic>? quota;
    final usageRes = results[1];
    if (usageRes.exitCode == 0) {
      try {
        final rawJson = jsonDecode(usageRes.stdout as String);
        quota = normalizeAgyUsageJson(rawJson);
      } catch (_) {}
    }

    _agyExe = agyExe;
    return LocalConnectResult(
      kind: LocalSubscriptionKind.gemini,
      models: models,
      quota: quota,
      accountSummary: accountInfo,
    );
  }

  void activateGemini(
    LocalSubscriptionModel model, {
    required List<LocalSubscriptionModel> allModels,
    Map<String, dynamic>? quota,
    String accountSummary = '',
  }) {
    _stopChatGptBridge();
    stateNotifier.value = LocalSubscriptionState(
      kind: LocalSubscriptionKind.gemini,
      activeModel: model,
      models: allModels,
      quota: quota,
      accountSummary: accountSummary,
    );
  }

  Future<void> refreshGeminiQuota() async {
    final current = stateNotifier.value;
    if (!current.isGemini) return;
    final exe = _agyExe ?? await resolveAgyExecutable();
    if (exe == null) return;
    try {
      final res = await Process.run(
        exe,
        const ['usage', '--output-format', 'json'],
        runInShell: _needsShell(exe),
      ).timeout(const Duration(seconds: 30));
      if (res.exitCode != 0) return;
      final parsed = normalizeAgyUsageJson(jsonDecode(res.stdout as String));
      if (stateNotifier.value.isGemini) {
        stateNotifier.value = stateNotifier.value.copyWith(quota: parsed);
      }
    } catch (_) {}
  }

  Future<LocalConnectResult> connectChatGpt({
    required void Function(String status) onStatus,
  }) async {
    if (!Platform.isWindows) {
      throw const LocalSubscriptionException('本机 ChatGPT 订阅通道仅支持 Windows 桌面端');
    }

    final dir = File(Platform.resolvedExecutable).parent;
    final exePath = resolvePlanWorkerExecutablePath(dir.path, isGemini: false);
    if (!await File(exePath).exists()) {
      throw const LocalSubscriptionException(
        '未找到本机桥接组件（MoyuPlan.exe），请确认已安装最新版 Windows 客户端',
      );
    }

    _stopChatGptBridge();
    final generation = _bridgeGeneration;
    onStatus('请在弹出的浏览器中登录 ChatGPT 并允许使用订阅额度…');

    final proc = await Process.start(
      exePath,
      const ['--bridge'],
      workingDirectory: File(exePath).parent.path,
    );
    if (generation != _bridgeGeneration) {
      proc.kill();
      throw const LocalSubscriptionException('本次 ChatGPT 连接已取消');
    }
    _bridgeProc = proc;
    unawaited(proc.stderr.drain<void>());

    final models = <LocalSubscriptionModel>[];
    final readyCompleter = Completer<void>();

    unawaited(() async {
      try {
        await for (final line in proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
          if (_bridgeProc != proc) break;
          Map<String, dynamic> event;
          try {
            event = jsonDecode(line) as Map<String, dynamic>;
          } catch (_) {
            continue;
          }
          if (event.containsKey('error')) {
            final msg = event['error']?.toString() ?? '连接 ChatGPT 失败';
            final reason = event['reason']?.toString().trim() ?? '';
            if (!readyCompleter.isCompleted) {
              readyCompleter.completeError(
                LocalSubscriptionException(
                  reason.isNotEmpty ? '$msg（$reason）' : msg,
                ),
              );
            }
            return;
          }
          if (event['models'] is List) {
            models.clear();
            for (final item in (event['models'] as List)) {
              if (item is Map) {
                final slug = (item['slug'] ?? '').toString().trim();
                final name = (item['name'] ?? slug).toString().trim();
                if (slug.isNotEmpty) {
                  models.add(LocalSubscriptionModel(id: slug, name: name));
                }
              } else if (item is String && item.trim().isNotEmpty) {
                models.add(LocalSubscriptionModel(id: item.trim(), name: item.trim()));
              }
            }
            onStatus('授权完成，正在准备本机推理桥接…');
          }
          if (event['bridge'] == true &&
              event['port'] is int &&
              event['ticket'] is String &&
              (event['ticket'] as String).isNotEmpty) {
            _bridgePort = event['port'] as int;
            _bridgeTicket = event['ticket'] as String;
            if (!readyCompleter.isCompleted) {
              readyCompleter.complete();
            }
          }
        }
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(
            const LocalSubscriptionException('ChatGPT 授权已取消或本机桥接已退出'),
          );
        }
      } catch (e) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(
            LocalSubscriptionException('连接 ChatGPT 桥接失败：$e'),
          );
        }
      } finally {
        if (_bridgeProc == proc) _stopChatGptBridge();
      }
    }());

    try {
      await readyCompleter.future.timeout(const Duration(minutes: 5));
    } catch (e) {
      if (_bridgeProc == proc) _stopChatGptBridge();
      if (e is LocalSubscriptionException) rethrow;
      throw const LocalSubscriptionException('等待 ChatGPT 授权超时，请重试');
    }

    if (_bridgeProc != proc) {
      throw const LocalSubscriptionException('本机 ChatGPT 桥接已退出，请重新接入');
    }
    if (models.isEmpty) {
      _stopChatGptBridge();
      throw const LocalSubscriptionException('当前 ChatGPT 套餐未返回可用模型');
    }

    return LocalConnectResult(
      kind: LocalSubscriptionKind.chatgpt,
      models: List<LocalSubscriptionModel>.unmodifiable(models),
    );
  }

  bool activateChatGpt(
    LocalSubscriptionModel model, {
    required List<LocalSubscriptionModel> allModels,
  }) {
    if (!isChatGptBridgeReady || allModels.isEmpty) {
      return false;
    }
    stateNotifier.value = LocalSubscriptionState(
      kind: LocalSubscriptionKind.chatgpt,
      activeModel: model,
      models: allModels,
    );
    return true;
  }

  void selectModel(LocalSubscriptionModel model) {
    final current = stateNotifier.value;
    if (!current.isActive) return;
    stateNotifier.value = current.copyWith(activeModel: model);
  }

  Stream<LocalStreamEvent> streamCompletion(
    List<Map<String, String>> messages,
  ) {
    final current = stateNotifier.value;
    if (!current.isActive) {
      return Stream<LocalStreamEvent>.error(
        const LocalSubscriptionException('尚未接入本机订阅模型'),
      );
    }
    if (current.isGemini) {
      return _streamViaAgy(current.activeModelId, messages);
    }
    return _streamViaChatGptBridge(current.activeModelId, messages);
  }

  Stream<LocalStreamEvent> _streamViaAgy(
    String modelId,
    List<Map<String, String>> messages,
  ) async* {
    final exe = _agyExe ?? await resolveAgyExecutable();
    if (exe == null) {
      throw const LocalSubscriptionException('未找到本机 agy 命令行工具，请重新接入 Gemini 订阅');
    }
    _agyExe = exe;
    _streamAborted = false;
    final myStreamGen = ++_streamGeneration;

    final prompt = buildLocalAgyPrompt(messages);
    final args = <String>[
      '--model',
      modelId,
      '--output-format',
      'stream-json',
      '--input-format',
      'text',
      '--disable-slash-commands',
    ];

    final useShell = _needsShell(exe);
    final proc = await Process.start(
      exe,
      args,
      workingDirectory: _safeAgyWorkspace().path,
      runInShell: useShell,
    );
    if (_streamAborted || myStreamGen != _streamGeneration) {
      _killAgyProcess(proc, viaShell: useShell);
      return;
    }
    _activeAgyProc = proc;
    _activeAgyViaShell = useShell;

    final stderrFuture = proc.stderr
        .transform(utf8.decoder)
        .join()
        .catchError((_) => '');
    try {
      proc.stdin.add(utf8.encode(prompt));
      await proc.stdin.flush();
      await proc.stdin.close();
    } catch (_) {}

    final finalUsage = <String, dynamic>{};
    var yielded = false;
    var sawResultEvent = false;
    var normalEof = false;

    try {
      await for (final rawLine in proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (_streamAborted || myStreamGen != _streamGeneration) break;
        final text = rawLine.trim();
        if (!text.startsWith('{')) continue;
        Map<String, dynamic> event;
        try {
          event = jsonDecode(text) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        final eventName = event['event'];
        if (eventName == 'step_update' && event['step_update'] is Map) {
          final step = event['step_update'] as Map;
          final delta = step['text_delta'];
          if (delta is String && delta.isNotEmpty) {
            yielded = true;
            yield LocalStreamEvent.delta(delta);
          }
          if (step['usage'] is Map) {
            _mergeAgyUsage(finalUsage, step['usage'] as Map);
          }
        } else if (eventName == 'result' && event['result'] is Map) {
          sawResultEvent = true;
          final res = event['result'] as Map;
          if (res['usage'] is Map) {
            _mergeAgyUsage(finalUsage, res['usage'] as Map);
          }
          final st = (res['status'] ?? '').toString().toLowerCase();
          if (st == 'error') {
            final errMsg = (res['error'] ?? 'Gemini 订阅返回错误').toString();
            final cap = isSubscriptionCapacityErrorText(errMsg);
            throw LocalSubscriptionException(
              cap
                  ? 'Gemini 所选模型当前算力满载，建议切换备用模型重试（$errMsg）'
                  : errMsg,
              atCapacity: cap,
            );
          }
          final respText = res['response'];
          if (!yielded && respText is String && respText.isNotEmpty) {
            yielded = true;
            yield LocalStreamEvent.delta(respText);
          }
        }
      }
      normalEof = !_streamAborted && myStreamGen == _streamGeneration;
    } finally {
      if (_activeAgyProc == proc) {
        _activeAgyProc = null;
        _activeAgyViaShell = false;
      }
      if (!normalEof) {
        _killAgyProcess(proc, viaShell: useShell);
      }
    }

    final exitCode = await proc.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        proc.kill();
        return -1;
      },
    );
    final errText = (await stderrFuture).trim();

    if (_streamAborted || myStreamGen != _streamGeneration) {
      return;
    }
    if (exitCode != 0) {
      final cap = isSubscriptionCapacityErrorText(errText);
      throw LocalSubscriptionException(
        cap
            ? 'Gemini 所选模型当前算力满载或临时繁忙，建议切换备用模型重试（$errText）'
            : (errText.isNotEmpty
                ? 'Gemini 订阅异常中断（退出码 $exitCode）：$errText'
                : 'Gemini 订阅异常中断（退出码 $exitCode），请检查登录状态与订阅额度'),
        atCapacity: cap,
      );
    }
    if (!sawResultEvent && yielded) {
      throw const LocalSubscriptionException(
        'Gemini 订阅回复未正常结束（连接中断），请重新生成',
      );
    }
    if (!yielded) {
      throw const LocalSubscriptionException(
        'Gemini 订阅未返回可用文本，请检查登录状态与额度',
      );
    }

    final promptTokens = (finalUsage['input_tokens'] as num?)?.toInt();
    final completionTokens = (finalUsage['output_tokens'] as num?)?.toInt();
    final cachedTokens = (finalUsage['cache_read_tokens'] as num?)?.toInt();
    final totalTokens = (promptTokens ?? 0) + (completionTokens ?? 0);
    yield LocalStreamEvent.done(
      usage: {
        if (promptTokens != null) 'promptTokens': promptTokens,
        if (cachedTokens != null) 'cachedTokens': cachedTokens,
        if (completionTokens != null) 'completionTokens': completionTokens,
        if (totalTokens > 0) 'totalTokens': totalTokens,
      },
    );
  }

  void _mergeAgyUsage(Map<String, dynamic> target, Map source) {
    for (final key in const [
      'input_tokens',
      'output_tokens',
      'thinking_tokens',
      'cache_read_tokens',
      'total_tokens',
    ]) {
      if (source[key] != null) {
        target[key] = source[key];
      }
    }
  }

  Stream<LocalStreamEvent> _streamViaChatGptBridge(
    String modelId,
    List<Map<String, String>> messages,
  ) async* {
    final port = _bridgePort;
    final ticket = _bridgeTicket;
    const reconnect = '请在模型选择中点击「接入 ChatGPT 订阅」重新授权';
    if (port == null || ticket == null || state.needsChatGptReconnect) {
      throw const LocalSubscriptionException('本机 ChatGPT 桥接未就绪，$reconnect');
    }
    _streamAborted = false;
    final myStreamGen = ++_streamGeneration;
    final client = http.Client();
    _activeBridgeHttp = client;

    try {
      final req = http.Request(
        'POST',
        Uri.parse('http://127.0.0.1:$port/api/bridge/stream'),
      );
      req.headers['Authorization'] = 'Bearer $ticket';
      req.headers['Content-Type'] = 'application/json; charset=utf-8';
      req.headers['Accept'] = 'text/event-stream';
      req.body = jsonEncode({'model': modelId, 'messages': messages});

      final resp = await client.send(req);
      if (resp.statusCode == 401) {
        if (_bridgeTicket == ticket) _stopChatGptBridge();
        throw const LocalSubscriptionException('本机 ChatGPT 桥接凭证无效，$reconnect');
      }
      if (resp.statusCode != 200) {
        throw LocalSubscriptionException('本机 ChatGPT 桥接返回 HTTP ${resp.statusCode}');
      }

      String currentEvent = 'message';
      final dataBuf = StringBuffer();
      var yielded = false;
      var completed = false;
      Map<String, dynamic>? usageMap;

      await for (final line in resp.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (_streamAborted || myStreamGen != _streamGeneration) break;
        if (line.isEmpty) {
          if (dataBuf.isNotEmpty) {
            final payload = jsonDecode(dataBuf.toString());
            dataBuf.clear();
            if (payload is Map<String, dynamic>) {
              if (currentEvent == 'chunk') {
                final d = payload['delta']?.toString() ?? '';
                if (d.isNotEmpty) {
                  yielded = true;
                  yield LocalStreamEvent.delta(d);
                }
              } else if (currentEvent == 'done') {
                completed = true;
                final u = payload['usage'];
                if (u is Map) {
                  final pTok = (u['prompt_tokens'] as num?)?.toInt();
                  final cTok = (u['cached_tokens'] as num?)?.toInt();
                  final oTok = (u['completion_tokens'] as num?)?.toInt();
                  usageMap = {
                    if (pTok != null) 'promptTokens': pTok,
                    if (cTok != null) 'cachedTokens': cTok,
                    if (oTok != null) 'completionTokens': oTok,
                    if (pTok != null || oTok != null)
                      'totalTokens': (pTok ?? 0) + (oTok ?? 0),
                  };
                }
                break;
              } else if (currentEvent == 'error') {
                final message = payload['message']?.toString() ?? 'ChatGPT 订阅生成失败';
                final cap = payload['at_capacity'] == true ||
                    isSubscriptionCapacityErrorText(message);
                if (payload['reauthorize'] == true) {
                  if (_bridgeTicket == ticket) _stopChatGptBridge();
                  throw LocalSubscriptionException('$message。$reconnect');
                }
                throw LocalSubscriptionException(message, atCapacity: cap);
              }
            }
          }
          currentEvent = 'message';
        } else if (line.startsWith('event:')) {
          currentEvent = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          if (dataBuf.isNotEmpty) dataBuf.writeln();
          dataBuf.write(line.substring(5).trim());
        }
      }

      if (_streamAborted || myStreamGen != _streamGeneration) {
        return;
      }
      if (!completed) {
        throw const LocalSubscriptionException('ChatGPT 桥接连接中断，请重试');
      }
      if (!yielded) {
        throw const LocalSubscriptionException('ChatGPT 订阅未返回可用文本');
      }
      yield LocalStreamEvent.done(usage: usageMap);
    } finally {
      if (_activeBridgeHttp == client) _activeBridgeHttp = null;
      client.close();
    }
  }

  void abortActiveStream() {
    _streamAborted = true;
    _streamGeneration++;
    final proc = _activeAgyProc;
    final viaShell = _activeAgyViaShell;
    _activeAgyProc = null;
    _activeAgyViaShell = false;
    _killAgyProcess(proc, viaShell: viaShell);
    _activeBridgeHttp?.close();
    _activeBridgeHttp = null;
  }

  void disconnect() {
    abortActiveStream();
    _stopChatGptBridge();
    stateNotifier.value = const LocalSubscriptionState.disconnected();
  }
}

LocalSubscriptionManager get localSubscriptionManager =>
    LocalSubscriptionManager.instance;
