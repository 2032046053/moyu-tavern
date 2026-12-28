import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 墨屿酒馆独立后端 HTTP + SSE 客户端（默认直连 https://tavern.moyubooks.icu）
class TavernApiClient {
  TavernApiClient._();
  static final TavernApiClient instance = TavernApiClient._();

  static const String defaultBaseUrl = bool.fromEnvironment('MOYU_LOCAL_PLAN')
      ? 'http://127.0.0.1:8000'
      : 'https://tavern.moyubooks.icu';

  // 复用持久化 HTTP 客户端（启用 TCP/TLS Keep-Alive 连接复用，减少频繁握手）
  final http.Client _client = http.Client();
  // 在途 GET 请求并发去重表：避免首屏或切页同时重复拉取相同列表
  final Map<String, Future<Map<String, dynamic>>> _inFlightGets = {};

  String _baseUrl = defaultBaseUrl;
  String? _accessToken;
  int _sessionEpoch = 0;
  int get sessionEpoch => _sessionEpoch;
  void Function()? onUnauthorized;
  void Function(Map<String, dynamic> info)? onMaintenance;

  static String get currentClientPlatform {
    if (kIsWeb) return 'web';
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        return 'windows';
      case TargetPlatform.android:
        return 'android';
      case TargetPlatform.iOS:
        return 'ios';
      case TargetPlatform.macOS:
        return 'macos';
      case TargetPlatform.linux:
        return 'linux';
      default:
        return 'web';
    }
  }

  // 请求发出时的会话已结束时，连成功响应也不可交给新账号。
  void _checkSession(int epoch) {
    if (epoch != _sessionEpoch) throw const ApiException('登录会话已变更，请重试');
  }

  void _checkResponse(http.BaseResponse response, int epoch) {
    _checkSession(epoch);
    if (response.statusCode != 401 || !hasToken || planKind != null) return;
    final path = response.request?.url.path ?? '';
    if (RegExp(r'^/api/(?:auth/(?:login|register|2fa|change-password)|bridge)(?:/|$)')
        .hasMatch(path)) {
      return;
    }
    onUnauthorized?.call();
  }
  String? _planModel;
  String? get planModel => _planModel;

  // Gemini (Antigravity) 订阅通道状态
  String? _geminiModel;
  String? get geminiModel => _geminiModel;
  Map<String, dynamic>? _geminiQuota;
  Map<String, dynamic>? get geminiQuota => _geminiQuota;
  String? get planKind => _geminiModel != null ? 'gemini' : (_planModel != null ? 'chatgpt' : null);

  void startLocalPlan(int port, String ticket, String model) {
    _geminiModel = null;
    _geminiQuota = null;
    _planModel = model;
    configure(baseUrl: 'http://127.0.0.1:$port', accessToken: ticket);
  }
  void startLocalGeminiPlan(int port, String ticket, String model, Map<String, dynamic>? quota) {
    _planModel = null;
    _geminiModel = model;
    _geminiQuota = quota;
    configure(baseUrl: 'http://127.0.0.1:$port', accessToken: ticket);
  }
  void clearLocalPlan() {
    _planModel = null;
    _geminiModel = null;
    _geminiQuota = null;
    _baseUrl = defaultBaseUrl;
    clearToken();
  }

  String get baseUrl => _baseUrl;
  String? get accessToken => _accessToken;
  bool get hasToken => _accessToken != null && _accessToken!.isNotEmpty;

  void configure({String? baseUrl, String? accessToken}) {
    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      _baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    }
    _sessionEpoch++;
    _accessToken = accessToken;
  }

  void clearToken() {
    _sessionEpoch++;
    _accessToken = null;
  }

  Map<String, String> _headers({bool jsonBody = true}) {
    return {
      if (jsonBody) 'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'X-Tavern-Platform': currentClientPlatform,
      if (hasToken) 'Authorization': 'Bearer $_accessToken',
    };
  }

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Map<String, dynamic> _decodeResponse(http.Response resp, int epoch) {
    _checkResponse(resp, epoch);
    Map<String, dynamic> body = const {};
    if (resp.bodyBytes.isNotEmpty) {
      try {
        final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
        if (decoded is Map<String, dynamic>) {
          body = decoded;
        }
      } catch (_) {}
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return body;
    }
    if (resp.statusCode == 503 && body['maintenance'] == true) {
      onMaintenance?.call(body);
    }
    final rawDetail = body['detail']?.toString() ??
        body['message']?.toString() ??
        '请求失败 (HTTP ${resp.statusCode})';
    final detail = _friendlyHttpErrorDetail(rawDetail, resp.statusCode);
    throw ApiException(detail, statusCode: resp.statusCode);
  }

  static String _friendlyHttpErrorDetail(String rawDetail, int statusCode) {
    final low = rawDetail.toLowerCase();
    final isCf = (statusCode >= 520 && statusCode <= 524) ||
        low.contains('cloudflare') ||
        low.contains('invalid or incomplete response');
    if (isCf) {
      if (statusCode == 524 || low.contains('timeout')) {
        return '服务器响应超时 (Cloudflare HTTP $statusCode)，请稍后重试';
      }
      return '服务器网关临时波动或连接中断 (Cloudflare HTTP $statusCode)，请稍后重试';
    }
    return rawDetail;
  }

  Future<Map<String, dynamic>> fetchSystemBroadcast() async {
    final plat = Uri.encodeQueryComponent(currentClientPlatform);
    return getJson('/api/system/broadcast?platform=$plat');
  }

  Future<Map<String, dynamic>> getJson(String path) {
    final epoch = _sessionEpoch;
    final dedupKey = '$epoch|$path';
    final existing = _inFlightGets[dedupKey];
    if (existing != null) {
      return existing;
    }
    final future = () async {
      final resp = await _client
          .get(_uri(path), headers: _headers(jsonBody: false))
          .timeout(const Duration(seconds: 20));
      return _decodeResponse(resp, epoch);
    }();
    _inFlightGets[dedupKey] = future;
    return future.whenComplete(() {
      if (identical(_inFlightGets[dedupKey], future)) {
        _inFlightGets.remove(dedupKey);
      }
    });
  }

  Future<Map<String, dynamic>> postChatRequest(
    String path,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final epoch = _sessionEpoch;
    final random = Random.secure();
    final key = base64UrlEncode(List.generate(16, (_) => random.nextInt(256)));
    final headers = {..._headers(), 'Idempotency-Key': key};
    final body = jsonEncode(payload);
    Future<Map<String, dynamic>> send() async {
      _checkSession(epoch);
      final response = await _client
          .post(_uri(path), headers: headers, body: body)
          .timeout(timeout);
      return _decodeResponse(response, epoch);
    }
    try {
      return await send();
    } on TimeoutException {
      return send();
    } on http.ClientException {
      return send();
    }
  }

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final epoch = _sessionEpoch;
    final resp = await _client
        .post(
          _uri(path),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(timeout);
    return _decodeResponse(resp, epoch);
  }

  Future<Map<String, dynamic>> putJson(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final epoch = _sessionEpoch;
    final resp = await _client
        .put(
          _uri(path),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp, epoch);
  }

  Future<Map<String, dynamic>> patchJson(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final epoch = _sessionEpoch;
    final resp = await _client
        .patch(
          _uri(path),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp, epoch);
  }

  Future<Map<String, dynamic>> deleteJson(String path) async {
    final epoch = _sessionEpoch;
    final resp = await _client
        .delete(_uri(path), headers: _headers(jsonBody: false))
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp, epoch);
  }

  Future<String> uploadVoiceForAsr(String filePath) async {
    final epoch = _sessionEpoch;
    final request = http.MultipartRequest('POST', _uri('/api/audio/transcribe'));
    if (hasToken) {
      request.headers['Authorization'] = 'Bearer $_accessToken';
    }
    request.files.add(await http.MultipartFile.fromPath('file', filePath));
    _checkSession(epoch);
    final streamed =
        await _client.send(request).timeout(const Duration(seconds: 40));
    final resp = await http.Response.fromStream(streamed);
    final data = _decodeResponse(resp, epoch);
    return (data['text'] ?? '').toString().trim();
  }

  /// 上传动态或静态立绘（WebP / GIF / MP4 / WebM / PNG / JPG），支持附加静态封面图
  Future<Map<String, dynamic>> uploadPortraitMediaBytes(
    Uint8List bytes, {
    required String filename,
    Uint8List? posterBytes,
    String? posterFilename,
  }) async {
    final epoch = _sessionEpoch;
    final lower = filename.toLowerCase();
    final isVideo =
        lower.endsWith('.mp4') || lower.endsWith('.webm') || lower.endsWith('.m4v');

    if (!hasToken) {
      if (isVideo) {
        throw const ApiException('请先登录账号后再上传 MP4 / WebM 动态立绘视频');
      }
      final mime = lower.endsWith('.gif')
          ? 'image/gif'
          : lower.endsWith('.webp')
              ? 'image/webp'
              : lower.endsWith('.png')
                  ? 'image/png'
                  : 'image/jpeg';
      final dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      final isAnim = lower.endsWith('.gif') || lower.endsWith('.webp');
      return {
        'portraitType': isAnim ? 'animated_image' : 'image',
        'portraitUrl': dataUrl,
        'mediaUrl': dataUrl,
        'posterUrl': '',
        'portraitMeta': {
          'mediaUrl': dataUrl,
          'format': lower.endsWith('.gif')
              ? 'gif'
              : lower.endsWith('.webp')
                  ? 'webp'
                  : lower.endsWith('.png')
                      ? 'png'
                      : 'jpg',
          'animated': isAnim,
          'loop': isAnim,
        },
      };
    }

    final request =
        http.MultipartRequest('POST', _uri('/api/portraits/upload'));
    request.headers['Authorization'] = 'Bearer $_accessToken';
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: filename),
    );
    if (posterBytes != null && posterBytes.isNotEmpty) {
      request.files.add(
        http.MultipartFile.fromBytes(
          'poster',
          posterBytes,
          filename: (posterFilename == null || posterFilename.isEmpty)
              ? 'poster.png'
              : posterFilename,
        ),
      );
    }
    final streamed =
        await _client.send(request).timeout(const Duration(seconds: 90));
    final resp = await http.Response.fromStream(streamed);
    return _decodeResponse(resp, epoch);
  }

  /// 上传真 Live2D Cubism 模型（支持 .zip 整包或 .model3.json + .moc3 + 贴图散文件）
  Future<Map<String, dynamic>> uploadLive2dFiles(
    List<({String filename, Uint8List bytes})> files, {
    Uint8List? posterBytes,
    String? posterFilename,
  }) async {
    final epoch = _sessionEpoch;
    if (!hasToken) {
      throw const ApiException('请先登录账号后再上传 Live2D（.moc3 / .zip）模型');
    }
    if (files.isEmpty) {
      throw const ApiException('请选择 Live2D 模型文件');
    }

    final request =
        http.MultipartRequest('POST', _uri('/api/portraits/live2d/upload'));
    request.headers['Authorization'] = 'Bearer $_accessToken';
    for (final item in files) {
      request.files.add(
        http.MultipartFile.fromBytes(
          'files',
          item.bytes,
          filename: item.filename.isEmpty ? 'model.moc3' : item.filename,
        ),
      );
    }
    if (posterBytes != null && posterBytes.isNotEmpty) {
      request.files.add(
        http.MultipartFile.fromBytes(
          'poster',
          posterBytes,
          filename: (posterFilename == null || posterFilename.isEmpty)
              ? 'poster.png'
              : posterFilename,
        ),
      );
    }
    final streamed =
        await _client.send(request).timeout(const Duration(seconds: 120));
    final resp = await http.Response.fromStream(streamed);
    return _decodeResponse(resp, epoch);
  }

  /// 校验并接入远程或站内 Live2D（.model3.json）模型地址
  Future<Map<String, dynamic>> validateLive2dModelUrl(
    String modelUrl, {
    String posterUrl = '',
    double scale = 1.0,
    double offsetX = 0.0,
    double offsetY = 0.0,
    bool interactive = true,
  }) async {
    if (!hasToken) {
      throw const ApiException('请先登录账号后再校验并接入 Live2D 模型地址');
    }
    return postJson('/api/portraits/live2d/validate-url', {
      'modelUrl': modelUrl,
      'posterUrl': posterUrl,
      'scale': scale,
      'offsetX': offsetX,
      'offsetY': offsetY,
      'interactive': interactive,
    });
  }

  /// 直接更新指定角色的立绘（静态 / 动态 WebP / GIF / MP4 / Live2D）
  Future<Map<String, dynamic>> updateCharacterPortrait(
    String characterId, {
    required String portraitUrl,
    required String portraitType,
    required Map<String, dynamic> portraitMeta,
  }) async {
    return putJson('/api/characters/$characterId/portrait', {
      'portraitUrl': portraitUrl,
      'portraitType': portraitType,
      'portraitMeta': portraitMeta,
    });
  }

  /// 上传相册选取的图片字节流（支持 Android 与 Web，返回可直连的图片 URL）
  Future<String> uploadImageBytes(
    Uint8List bytes, {
    required String filename,
  }) async {
    final epoch = _sessionEpoch;
    if (!hasToken) {
      final lower = filename.toLowerCase();
      final mime = lower.endsWith('.png')
          ? 'image/png'
          : lower.endsWith('.webp')
              ? 'image/webp'
              : 'image/jpeg';
      return 'data:$mime;base64,${base64Encode(bytes)}';
    }

    final request = http.MultipartRequest('POST', _uri('/api/auth/upload-image'));
    request.headers['Authorization'] = 'Bearer $_accessToken';
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: filename),
    );
    final streamed =
        await _client.send(request).timeout(const Duration(seconds: 45));
    final resp = await http.Response.fromStream(streamed);
    final data = _decodeResponse(resp, epoch);
    final rawUrl = (data['url'] ?? '').toString().trim();
    if (rawUrl.isEmpty) {
      throw const ApiException('服务器未返回图片地址');
    }
    if (rawUrl.startsWith('/')) {
      return '$_baseUrl$rawUrl';
    }
    return rawUrl;
  }

  Future<Uint8List> exportCharacterCard(String id, String format) async {
    final epoch = _sessionEpoch;
    final response = await _client.get(
      _uri('/api/characters/${Uri.encodeComponent(id)}/export?format=$format'),
      headers: _headers(jsonBody: false),
    ).timeout(const Duration(seconds: 30));
    _checkSession(epoch);
    if (response.statusCode != 200) _decodeResponse(response, epoch);
    return response.bodyBytes;
  }

  /// 直接上传 SillyTavern PNG 角色卡原图或 JSON 角色卡文件至后端解析入库
  Future<Map<String, dynamic>> importCharacterCardBytes(
    Uint8List bytes, {
    required String filename,
  }) async {
    final epoch = _sessionEpoch;
    if (!hasToken) {
      throw const ApiException('请先登录账号后再导入 PNG 角色卡文件');
    }
    final request =
        http.MultipartRequest('POST', _uri('/api/characters/import-card'));
    request.headers['Authorization'] = 'Bearer $_accessToken';
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: filename),
    );
    final streamed =
        await _client.send(request).timeout(const Duration(seconds: 45));
    final resp = await http.Response.fromStream(streamed);
    return _decodeResponse(resp, epoch);
  }

  /// 上传第三方插件包（.zip SillyTavern 扩展包或 .json 规则/正则插件）至后端安全安装
  Future<Map<String, dynamic>> installPluginFileBytes(
    Uint8List bytes, {
    required String filename,
  }) async {
    final epoch = _sessionEpoch;
    if (!hasToken) {
      throw const ApiException('请先登录账号后再安装第三方插件');
    }
    final request =
        http.MultipartRequest('POST', _uri('/api/plugins/install-file'));
    request.headers['Authorization'] = 'Bearer $_accessToken';
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: filename),
    );
    final streamed =
        await _client.send(request).timeout(const Duration(seconds: 60));
    final resp = await http.Response.fromStream(streamed);
    return _decodeResponse(resp, epoch);
  }

  Future<Map<String, dynamic>> getTaskStatus(String taskId) =>
      getJson('/api/tasks/$taskId/status');

  Future<Map<String, dynamic>> getChatSyncState(String chatId) =>
      getJson('/api/chats/$chatId/sync-state');

  /// 订阅后端异步生成任务 SSE 实时流（取消订阅时立刻关闭底层 HTTP 连接，防止静默等待期泄漏连接或抛出未捕获断流异常）
  Stream<({String event, Map<String, dynamic> data})> subscribeTaskSse(
    String taskId,
  ) {
    final epoch = _sessionEpoch;
    final client = http.Client();
    late final StreamController<({String event, Map<String, dynamic> data})>
        controller;
    StreamSubscription<String>? lineSub;
    Completer<void>? done;
    var cancelled = false;

    void cleanup() {
      if (cancelled) return;
      cancelled = true;
      final sub = lineSub;
      lineSub = null;
      if (sub != null) {
        unawaited(sub.cancel().catchError((_) {}));
      }
      client.close();
      if (done != null && !done!.isCompleted) {
        done!.complete();
      }
    }

    controller = StreamController<({String event, Map<String, dynamic> data})>(
      onListen: () {
        unawaited(() async {
          try {
            final req = http.Request(
              'GET',
              _uri('/api/tasks/$taskId/stream'),
            );
            req.headers['Accept'] = 'text/event-stream';
            if (hasToken) {
              req.headers['Authorization'] = 'Bearer $_accessToken';
            }

            final streamed =
                await client.send(req).timeout(const Duration(seconds: 25));
            if (cancelled) return;
            _checkResponse(streamed, epoch);
            if (streamed.statusCode >= 400) {
              throw ApiException(
                '流式连接失败 (${streamed.statusCode})',
                statusCode: streamed.statusCode,
              );
            }

            var currentEvent = 'message';
            done = Completer<void>();
            lineSub = streamed.stream
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .timeout(const Duration(seconds: 90))
                .listen(
                  (line) {
                    if (cancelled || controller.isClosed) return;
                    try {
                      _checkSession(epoch);
                    } catch (e, st) {
                      if (!controller.isClosed) controller.addError(e, st);
                      if (done != null && !done!.isCompleted) done!.complete();
                      return;
                    }
                    if (line.isEmpty || line.startsWith(':')) return;
                    if (line.startsWith('event:')) {
                      currentEvent = line.substring(6).trim();
                    } else if (line.startsWith('data:')) {
                      final rawJson = line.substring(5).trim();
                      try {
                        final parsed = jsonDecode(rawJson);
                        if (parsed is Map<String, dynamic>) {
                          if (!controller.isClosed) {
                            controller.add((event: currentEvent, data: parsed));
                          }
                          if (currentEvent == 'done' ||
                              currentEvent == 'error') {
                            if (done != null && !done!.isCompleted) {
                              done!.complete();
                            }
                          }
                        }
                      } catch (_) {}
                    }
                  },
                  onError: (Object err, StackTrace st) {
                    if (!cancelled && !controller.isClosed) {
                      controller.addError(err, st);
                    }
                    if (done != null && !done!.isCompleted) done!.complete();
                  },
                  onDone: () {
                    if (done != null && !done!.isCompleted) done!.complete();
                  },
                  cancelOnError: true,
                );
            await done!.future;
          } catch (err, st) {
            if (!cancelled && !controller.isClosed) {
              controller.addError(err, st);
            }
          } finally {
            cleanup();
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
          }
        }());
      },
      onCancel: cleanup,
    );

    return controller.stream;
  }
}
