import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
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

  static const String defaultBaseUrl = 'https://tavern.moyubooks.icu';

  String _baseUrl = defaultBaseUrl;
  String? _accessToken;

  String get baseUrl => _baseUrl;
  String? get accessToken => _accessToken;
  bool get hasToken => _accessToken != null && _accessToken!.isNotEmpty;

  void configure({String? baseUrl, String? accessToken}) {
    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      _baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    }
    _accessToken = accessToken;
  }

  void clearToken() {
    _accessToken = null;
  }

  Map<String, String> _headers({bool jsonBody = true}) {
    return {
      if (jsonBody) 'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      if (hasToken) 'Authorization': 'Bearer $_accessToken',
    };
  }

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Map<String, dynamic> _decodeResponse(http.Response resp) {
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
    final detail = body['detail']?.toString() ??
        body['message']?.toString() ??
        '请求失败 (HTTP ${resp.statusCode})';
    throw ApiException(detail, statusCode: resp.statusCode);
  }

  Future<Map<String, dynamic>> getJson(String path) async {
    final resp = await http
        .get(_uri(path), headers: _headers(jsonBody: false))
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp);
  }

  Future<Map<String, dynamic>> postChatRequest(
    String path, Map<String, dynamic> payload,
  ) async {
    final random = Random.secure();
    final key = base64UrlEncode(List.generate(16, (_) => random.nextInt(256)));
    final headers = {..._headers(), 'Idempotency-Key': key};
    final body = jsonEncode(payload);
    Future<Map<String, dynamic>> send() async {
      final response = await http.post(_uri(path), headers: headers, body: body)
          .timeout(const Duration(seconds: 25));
      return _decodeResponse(response);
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
    final resp = await http
        .post(
          _uri(path),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(timeout);
    return _decodeResponse(resp);
  }

  Future<Map<String, dynamic>> putJson(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final resp = await http
        .put(
          _uri(path),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp);
  }

  Future<Map<String, dynamic>> patchJson(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final resp = await http
        .patch(
          _uri(path),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp);
  }

  Future<Map<String, dynamic>> deleteJson(String path) async {
    final resp = await http
        .delete(_uri(path), headers: _headers(jsonBody: false))
        .timeout(const Duration(seconds: 20));
    return _decodeResponse(resp);
  }

  Future<String> uploadVoiceForAsr(String filePath) async {
    final request = http.MultipartRequest('POST', _uri('/api/audio/transcribe'));
    if (hasToken) {
      request.headers['Authorization'] = 'Bearer $_accessToken';
    }
    request.files.add(await http.MultipartFile.fromPath('file', filePath));
    final streamed = await request.send().timeout(const Duration(seconds: 40));
    final resp = await http.Response.fromStream(streamed);
    final data = _decodeResponse(resp);
    return (data['text'] ?? '').toString().trim();
  }

  /// 上传相册选取的图片字节流（支持 Android 与 Web，返回可直连的图片 URL）
  Future<String> uploadImageBytes(
    Uint8List bytes, {
    required String filename,
  }) async {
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
    final streamed = await request.send().timeout(const Duration(seconds: 45));
    final resp = await http.Response.fromStream(streamed);
    final data = _decodeResponse(resp);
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
    final response = await http.get(
      _uri('/api/characters/${Uri.encodeComponent(id)}/export?format=$format'),
      headers: _headers(jsonBody: false),
    ).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) _decodeResponse(response);
    return response.bodyBytes;
  }

  /// 直接上传 SillyTavern PNG 角色卡原图或 JSON 角色卡文件至后端解析入库
  Future<Map<String, dynamic>> importCharacterCardBytes(
    Uint8List bytes, {
    required String filename,
  }) async {
    if (!hasToken) {
      throw const ApiException('请先登录账号后再导入 PNG 角色卡文件');
    }
    final request =
        http.MultipartRequest('POST', _uri('/api/characters/import-card'));
    request.headers['Authorization'] = 'Bearer $_accessToken';
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: filename),
    );
    final streamed = await request.send().timeout(const Duration(seconds: 45));
    final resp = await http.Response.fromStream(streamed);
    return _decodeResponse(resp);
  }

  /// 订阅后端异步生成任务 SSE 实时流
  Stream<({String event, Map<String, dynamic> data})> subscribeTaskSse(
    String taskId,
  ) async* {
    final client = http.Client();
    try {
      final tokenParam =
          hasToken ? '?token=${Uri.encodeQueryComponent(_accessToken!)}' : '';
      final req = http.Request(
        'GET',
        _uri('/api/tasks/$taskId/stream$tokenParam'),
      );
      req.headers['Accept'] = 'text/event-stream';
      if (hasToken) {
        req.headers['Authorization'] = 'Bearer $_accessToken';
      }

      final streamed = await client.send(req);
      if (streamed.statusCode >= 400) {
        throw ApiException('流式连接失败 (${streamed.statusCode})');
      }

      var currentEvent = 'message';
      await for (final line in streamed.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (line.isEmpty) continue;
        if (line.startsWith('event:')) {
          currentEvent = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          final rawJson = line.substring(5).trim();
          try {
            final parsed = jsonDecode(rawJson);
            if (parsed is Map<String, dynamic>) {
              yield (event: currentEvent, data: parsed);
              if (currentEvent == 'done' || currentEvent == 'error') {
                break;
              }
            }
          } catch (_) {}
        }
      }
    } finally {
      client.close();
    }
  }
}
