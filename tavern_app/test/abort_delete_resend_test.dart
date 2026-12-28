import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/features/chat/data/mock_chat_repository.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides? savedOverrides;

  setUpAll(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDownAll(() {
    HttpOverrides.global = savedOverrides;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('中断生成 -> 删除消息 -> 重发新消息 竞态隔离回归测试', () {
    test('中断后删除延迟返回期间：同步探针不会拉回旧消息，且新消息必等 abort 与 DELETE 完成后才发出',
        () async {
      final events = <String>[];
      var sendCount = 0;
      var syncProbeCount = 0;
      final firstSseKeepaliveSent = Completer<void>();
      final serverMessages = <Map<String, dynamic>>[
        {
          'id': 'msg_open',
          'seq': 1,
          'role': 'assistant',
          'branches': ['欢迎来到墨屿酒馆。'],
          'activeBranchIndex': 0,
        },
      ];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        TavernApiClient.instance.clearLocalPlan();
      });

      server.listen((req) async {
        final path = req.uri.path;
        final method = req.method;

        if (method == 'GET' && path == '/api/chats/by-character/char_race') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chat': {
                'id': 'chat_race_1',
                'activeWorldlineName': '当前主线',
                'syncFingerprint': 'fp_${serverMessages.length}',
              },
              'messages': serverMessages,
              'activeTask': null,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_race_1/sync-state') {
          syncProbeCount++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chatId': 'chat_race_1',
              'activeWorldlineName': '当前主线',
              'syncFingerprint': 'fp_changed_$syncProbeCount',
              'activeTask': null,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_race_1/group' ||
            path == '/api/chats/chat_race_1/estimate') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await req.response.close();
          return;
        }
        if (method == 'POST' && path == '/api/chats/chat_race_1/messages') {
          final raw = await utf8.decoder.bind(req).join();
          final body = jsonDecode(raw) as Map<String, dynamic>;
          final content = body['content']?.toString() ?? '';
          sendCount++;
          events.add('post:$content');
          if (sendCount == 1) {
            final u1 = {
              'id': 'msg_u1',
              'seq': 2,
              'role': 'user',
              'branches': [content],
              'activeBranchIndex': 0,
            };
            final a1 = {
              'id': 'msg_a1',
              'seq': 3,
              'role': 'assistant',
              'branches': [''],
              'activeBranchIndex': 0,
              'isStreaming': true,
            };
            serverMessages.addAll([u1, a1]);
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'taskId': 'tsk_a',
                'userMessage': u1,
                'assistantMessage': a1,
              }));
            await req.response.close();
            return;
          }
          final u2 = {
            'id': 'msg_u2',
            'seq': 4,
            'role': 'user',
            'branches': [content],
            'activeBranchIndex': 0,
          };
          final a2 = {
            'id': 'msg_a2',
            'seq': 5,
            'role': 'assistant',
            'branches': [''],
            'activeBranchIndex': 0,
            'isStreaming': true,
          };
          serverMessages.addAll([u2, a2]);
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'taskId': 'tsk_b',
              'userMessage': u2,
              'assistantMessage': a2,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_a/stream') {
          req.response.statusCode = 200;
          req.response.headers
              .set('content-type', 'text/event-stream; charset=utf-8');
          // 模拟尚未吐出任何正文，仅发送心跳
          req.response.add(utf8.encode(': keepalive\n\n'));
          await req.response.flush();
          if (!firstSseKeepaliveSent.isCompleted) {
            firstSseKeepaliveSent.complete();
          }
          await Future<void>.delayed(const Duration(seconds: 2));
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }
        if (path == '/api/tasks/tsk_a/abort') {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          events.add('abort:tsk_a');
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
          await req.response.close();
          return;
        }
        if (method == 'DELETE' && path == '/api/messages/msg_u1') {
          // 模拟较慢的 DELETE 网络往返
          await Future<void>.delayed(const Duration(milliseconds: 180));
          serverMessages.removeWhere(
            (m) => m['id'] == 'msg_u1' || m['id'] == 'msg_a1',
          );
          events.add('delete_done:msg_u1');
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'ok': true,
              'deletedMessageIds': ['msg_u1', 'msg_a1'],
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_b/stream') {
          req.response.statusCode = 200;
          req.response.headers
              .set('content-type', 'text/event-stream; charset=utf-8');
          req.response.add(
            utf8.encode(
              'event: done\ndata: ${jsonEncode({'content': '已按新消息宇宙飞船生成回复！'})}\n\n',
            ),
          );
          await req.response.flush();
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      TavernApiClient.instance.configure(
        baseUrl: 'http://127.0.0.1:${server.port}',
        accessToken: 'tok_race',
      );
      final controller = ChatSessionController(
        characterId: 'char_race',
        signedIn: true,
        characterName: '星野奏',
        userName: '旅人',
        enableStatusBar: false,
        chatRepository: MockChatRepository(),
        openingMessage: '欢迎来到墨屿酒馆。',
        initialLocation: '酒馆内室',
        initialAffinity: 60,
        downloadedBooks: const [],
      );
      addTearDown(controller.dispose);

      await _waitUntil(() => controller.state.remoteChatId == 'chat_race_1');

      // 1. 发送旧消息 A，待首条心跳到达（正文仍为空）立即点击停止
      expect(await controller.sendUserMessage('旧消息：苹果派'), isTrue);
      await firstSseKeepaliveSent.future;
      controller.stopGeneration();

      expect(controller.state.isGenerating, isFalse);
      // 零输出被中断后，气泡应明确展示「（已中断生成）」而非不可见空气泡
      expect(controller.state.messages.last.id, 'msg_a1');
      expect(controller.state.messages.last.content, '（已中断生成）');

      // 2. 触发删除用户消息 A（不 await），验证前端立即成对移除 user_a 与空壳 ai_a
      final deleteFuture = controller.deleteMessage('msg_u1');
      expect(controller.state.messages.any((m) => m.id == 'msg_u1'), isFalse);
      expect(controller.state.messages.any((m) => m.id == 'msg_a1'), isFalse);

      // 3. 删除在途期间触发跨端同步探针，必须避让且不能把旧消息拉回复活
      await controller.checkForRemoteUpdates();
      expect(syncProbeCount, 0);
      expect(controller.state.messages.any((m) => m.id == 'msg_u1'), isFalse);

      // 4. 不等 deleteFuture 完成立刻发送全新消息 B
      final sentB = await controller.sendUserMessage('新消息：宇宙飞船');
      expect(sentB, isTrue);
      await deleteFuture;
      await _waitUntil(() => !controller.state.isGenerating);

      // 验证严格时序：abort 与 delete_done 均先于 post(B)
      final idxAbort = events.indexOf('abort:tsk_a');
      final idxDel = events.indexOf('delete_done:msg_u1');
      final idxPostB = events.indexOf('post:新消息：宇宙飞船');
      expect(idxAbort, greaterThanOrEqualTo(0));
      expect(idxDel, greaterThanOrEqualTo(0));
      expect(idxPostB, greaterThan(idxAbort));
      expect(idxPostB, greaterThan(idxDel));

      // 最终会话列表中完全不含 A 或中断占位
      expect(controller.state.messages.map((m) => m.id).toList(), [
        'msg_open',
        'msg_u2',
        'msg_a2',
      ]);
      expect(controller.state.messages.last.content, '已按新消息宇宙飞船生成回复！');
    });

    test('POST /messages 仍在网络飞行中就点停止并秒发新消息：自动清理服务端孤儿后再发送 B',
        () async {
      final events = <String>[];
      final postAReceived = Completer<void>();
      final releasePostA = Completer<void>();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        TavernApiClient.instance.clearLocalPlan();
      });

      server.listen((req) async {
        final path = req.uri.path;
        final method = req.method;

        if (method == 'GET' && path == '/api/chats/by-character/char_orphan') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chat': {
                'id': 'chat_orphan_1',
                'activeWorldlineName': '当前主线',
                'syncFingerprint': 'fp_init',
              },
              'messages': [
                {
                  'id': 'msg_open',
                  'seq': 1,
                  'role': 'assistant',
                  'branches': ['开场白'],
                  'activeBranchIndex': 0,
                },
              ],
              'activeTask': null,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_orphan_1/group' ||
            path == '/api/chats/chat_orphan_1/estimate') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await req.response.close();
          return;
        }
        if (method == 'POST' && path == '/api/chats/chat_orphan_1/messages') {
          final raw = await utf8.decoder.bind(req).join();
          final body = jsonDecode(raw) as Map<String, dynamic>;
          final content = body['content']?.toString() ?? '';
          events.add('post:$content');
          if (content.contains('幽灵消息A')) {
            if (!postAReceived.isCompleted) postAReceived.complete();
            // 挂起响应，模拟用户在请求往返期间就点击了停止
            await releasePostA.future;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'taskId': 'tsk_orphan_a',
                'userMessage': {
                  'id': 'msg_orphan_u',
                  'seq': 2,
                  'role': 'user',
                  'branches': [content],
                  'activeBranchIndex': 0,
                },
                'assistantMessage': {
                  'id': 'msg_orphan_a',
                  'seq': 3,
                  'role': 'assistant',
                  'branches': [''],
                  'activeBranchIndex': 0,
                  'isStreaming': true,
                },
              }));
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'taskId': 'tsk_clean_b',
              'userMessage': {
                'id': 'msg_clean_u',
                'seq': 4,
                'role': 'user',
                'branches': [content],
                'activeBranchIndex': 0,
              },
              'assistantMessage': {
                'id': 'msg_clean_a',
                'seq': 5,
                'role': 'assistant',
                'branches': [''],
                'activeBranchIndex': 0,
                'isStreaming': true,
              },
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_orphan_a/abort') {
          events.add('abort:tsk_orphan_a');
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
          await req.response.close();
          return;
        }
        if (method == 'DELETE' &&
            (path == '/api/messages/msg_orphan_a' ||
                path == '/api/messages/msg_orphan_u')) {
          final id = path.split('/').last;
          events.add('delete:$id');
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'ok': true, 'deletedMessageIds': [id]}));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_clean_b/stream') {
          req.response.statusCode = 200;
          req.response.headers
              .set('content-type', 'text/event-stream; charset=utf-8');
          req.response.add(
            utf8.encode(
              'event: done\ndata: ${jsonEncode({'content': '干净回复B完成'})}\n\n',
            ),
          );
          await req.response.flush();
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      TavernApiClient.instance.configure(
        baseUrl: 'http://127.0.0.1:${server.port}',
        accessToken: 'tok_orphan',
      );
      final controller = ChatSessionController(
        characterId: 'char_orphan',
        signedIn: true,
        characterName: '星野奏',
        userName: '旅人',
        enableStatusBar: false,
        chatRepository: MockChatRepository(),
        openingMessage: '开场白',
        initialLocation: '酒馆内室',
        initialAffinity: 60,
        downloadedBooks: const [],
      );
      addTearDown(controller.dispose);

      await _waitUntil(() => controller.state.remoteChatId == 'chat_orphan_1');

      // 1. 发出请求 A（响应挂起中），等待请求抵达服务端后立刻点停止
      final sendAFuture = controller.sendUserMessage('慢网幽灵消息A');
      await postAReceived.future;
      controller.stopGeneration();
      expect(controller.state.isGenerating, isFalse);

      // 2. 在请求 A 尚未返回之前，用户立刻发送消息 B
      final sendBFuture = controller.sendUserMessage('紧随其后的正常消息B');

      // 3. 稍后放行请求 A 的响应
      await Future<void>.delayed(const Duration(milliseconds: 60));
      releasePostA.complete();

      expect(await sendAFuture, isFalse);
      expect(await sendBFuture, isTrue);
      await _waitUntil(() => !controller.state.isGenerating);

      // 验证：孤儿 A 的 abort + delete(ai) + delete(user) 必须全部先于 post(B)
      final idxAbort = events.indexOf('abort:tsk_orphan_a');
      final idxDelAi = events.indexOf('delete:msg_orphan_a');
      final idxDelUser = events.indexOf('delete:msg_orphan_u');
      final idxPostB = events.indexOf('post:紧随其后的正常消息B');

      expect(idxAbort, greaterThan(0));
      expect(idxDelAi, greaterThan(idxAbort));
      expect(idxDelUser, greaterThan(idxAbort));
      expect(idxPostB, greaterThan(idxDelAi));
      expect(idxPostB, greaterThan(idxDelUser));

      expect(controller.state.messages.map((m) => m.id).toList(), [
        'msg_open',
        'msg_clean_u',
        'msg_clean_a',
      ]);
      expect(controller.state.messages.last.content, '干净回复B完成');
    });

    test('兼容旧版服务端未返回 deletedMessageIds 时，前端仍自动补删紧随其后的空壳中断 AI 占位',
        () async {
      final deletedIds = <String>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        TavernApiClient.instance.clearLocalPlan();
      });

      server.listen((req) async {
        final path = req.uri.path;
        final method = req.method;

        if (method == 'GET' && path == '/api/chats/by-character/char_legacy') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chat': {
                'id': 'chat_legacy_1',
                'activeWorldlineName': '当前主线',
                'syncFingerprint': 'fp_legacy',
              },
              'messages': [
                {
                  'id': 'msg_open',
                  'seq': 1,
                  'role': 'assistant',
                  'branches': ['开场白'],
                  'activeBranchIndex': 0,
                },
                {
                  'id': 'msg_u1',
                  'seq': 2,
                  'role': 'user',
                  'branches': ['要删的旧问题'],
                  'activeBranchIndex': 0,
                },
                {
                  'id': 'msg_a1',
                  'seq': 3,
                  'role': 'assistant',
                  'branches': ['（已中断生成）'],
                  'activeBranchIndex': 0,
                },
              ],
              'activeTask': null,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_legacy_1/group' ||
            path == '/api/chats/chat_legacy_1/estimate') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await req.response.close();
          return;
        }
        if (method == 'DELETE' && path.startsWith('/api/messages/')) {
          final id = path.split('/').last;
          deletedIds.add(id);
          // 模拟旧版服务端仅返回 {"ok": true}
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      TavernApiClient.instance.configure(
        baseUrl: 'http://127.0.0.1:${server.port}',
        accessToken: 'tok_legacy',
      );
      final controller = ChatSessionController(
        characterId: 'char_legacy',
        signedIn: true,
        characterName: '星野奏',
        userName: '旅人',
        enableStatusBar: false,
        chatRepository: MockChatRepository(),
        openingMessage: '开场白',
        initialLocation: '酒馆内室',
        initialAffinity: 60,
        downloadedBooks: const [],
      );
      addTearDown(controller.dispose);

      await _waitUntil(() => controller.state.messages.length == 3);
      final ok = await controller.deleteMessage('msg_u1');
      expect(ok, isTrue);
      expect(deletedIds, ['msg_u1', 'msg_a1']);
      expect(controller.state.messages.map((m) => m.id).toList(), ['msg_open']);
    });
  });
}
