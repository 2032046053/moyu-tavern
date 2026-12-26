import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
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

  group('移动端切后台断流自愈 & 手机/电脑跨端聊天进度同步', () {
    test('手机切后台 SSE 断开不报错，切回前台自动向后端查询终态无损恢复完整回复', () async {
      var taskFinished = false;
      var statusPolls = 0;
      var abortCalls = 0;
      Completer<void>? dropSseCompleter;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        TavernApiClient.instance.clearLocalPlan();
      });

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/api/chats/by-character/char_bg') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chat': {
                'id': 'chat_bg_1',
                'activeWorldlineName': '当前主线',
                'syncFingerprint': 'fp_init',
              },
              'messages': [
                {
                  'id': 'msg_open',
                  'seq': 1,
                  'role': 'assistant',
                  'branches': ['欢迎来到墨屿酒馆。'],
                  'activeBranchIndex': 0,
                },
              ],
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_bg_1/group' ||
            path == '/api/chats/chat_bg_1/estimate') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_bg_1/messages') {
          await utf8.decoder.bind(req).join();
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'taskId': 'tsk_bg_1',
              'userMessage': {
                'id': 'msg_u1',
                'seq': 2,
                'role': 'user',
                'branches': ['我先切去回条微信'],
                'activeBranchIndex': 0,
              },
              'assistantMessage': {
                'id': 'msg_a1',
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
        if (path == '/api/tasks/tsk_bg_1/stream') {
          req.response.statusCode = 200;
          req.response.headers
              .set('content-type', 'text/event-stream; charset=utf-8');
          req.response.add(utf8.encode(': keepalive\n\n'));
          req.response.add(
            utf8.encode(
              'event: chunk\ndata: ${jsonEncode({'content': '夜色微凉，'})}\n\n',
            ),
          );
          await req.response.flush();
          dropSseCompleter = Completer<void>();
          await dropSseCompleter!.future;
          // 模拟手机切后台时系统突然关闭 SSE 连接（无 done 事件）
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_bg_1/status') {
          statusPolls++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'taskId': 'tsk_bg_1',
              'messageId': 'msg_a1',
              'branchIndex': 0,
              'finished': taskFinished,
              'aborted': false,
              'content': taskFinished
                  ? '夜色微凉，我已替你温好一壶梅子酒。'
                  : '夜色微凉，',
              'inlineImagePrompt':
                  taskFinished ? 'plum wine lantern portrait' : '',
              'statusData': taskFinished
                  ? {
                      'timeText': '23:45',
                      'location': '酒馆露台',
                      'mood': '温柔',
                      'affinity': 78,
                      'innerThought': '等你回来',
                    }
                  : null,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_bg_1/abort') {
          abortCalls++;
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
        accessToken: 'tok_bg',
      );
      final controller = ChatSessionController(
        characterId: 'char_bg',
        signedIn: true,
        characterName: '星野奏',
        userName: '旅人',
        enableStatusBar: true,
        chatRepository: MockChatRepository(),
        openingMessage: '欢迎来到墨屿酒馆。',
        initialLocation: '酒馆内室',
        initialAffinity: 60,
        downloadedBooks: const [],
      );
      addTearDown(controller.dispose);

      await _waitUntil(() => controller.state.remoteChatId == 'chat_bg_1');
      final sent = await controller.sendUserMessage('我先切去回条微信');
      expect(sent, isTrue);
      await _waitUntil(() => dropSseCompleter != null);

      // 1. 手机切入后台，随后 SSE 连接被系统强断
      controller.onAppLifecycleChanged(AppLifecycleState.paused);
      dropSseCompleter!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // 切后台断流时绝不能报「流式连接中断」错误，仍保持生成中等待回前台恢复
      expect(controller.state.streamError, isNull);
      expect(controller.state.isGenerating, isTrue);
      expect(abortCalls, 0);

      // 2. 服务端后台在手机息屏期间把回复生成完毕
      taskFinished = true;

      // 3. 手机切回前台：自动通过 /status 无损恢复完整正文、状态栏与插画提示词
      controller.onAppLifecycleChanged(AppLifecycleState.resumed);
      await _waitUntil(() => !controller.state.isGenerating);

      expect(statusPolls, greaterThanOrEqualTo(1));
      expect(controller.state.streamError, isNull);
      final lastMsg = controller.state.messages.last;
      expect(lastMsg.id, 'msg_a1');
      expect(lastMsg.content, '夜色微凉，我已替你温好一壶梅子酒。');
      expect(lastMsg.inlineImagePrompt, 'plum wine lantern portrait');
      expect(lastMsg.statusData?.location, '酒馆露台');
    });

    test('前台偶发断流自动重连 SSE 并继续接收剩余流式内容，dispose 绝不误杀后台任务', () async {
      var streamConnCount = 0;
      var abortCalls = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        TavernApiClient.instance.clearLocalPlan();
      });

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/api/chats/by-character/char_fg') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chat': {'id': 'chat_fg_1', 'syncFingerprint': 'fp_fg'},
              'messages': [
                {
                  'id': 'msg_open',
                  'seq': 1,
                  'role': 'assistant',
                  'branches': ['开场白'],
                  'activeBranchIndex': 0,
                },
              ],
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_fg_1/group' ||
            path == '/api/chats/chat_fg_1/estimate') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_fg_1/messages') {
          await utf8.decoder.bind(req).join();
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'taskId': 'tsk_fg_1',
              'userMessage': {
                'id': 'msg_u1',
                'seq': 2,
                'role': 'user',
                'branches': ['继续讲故事'],
                'activeBranchIndex': 0,
              },
              'assistantMessage': {
                'id': 'msg_a1',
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
        if (path == '/api/tasks/tsk_fg_1/stream') {
          streamConnCount++;
          req.response.statusCode = 200;
          req.response.headers
              .set('content-type', 'text/event-stream; charset=utf-8');
          if (streamConnCount == 1) {
            // 首次连接吐完前半句后网络抖动断开
            req.response.add(
              utf8.encode(
                'event: chunk\ndata: ${jsonEncode({'content': '前半段剧情，'})}\n\n',
              ),
            );
            await req.response.flush();
            await req.response.close();
            return;
          }
          // 自动重连后服务端推送 keepalive + 完整终态
          req.response.add(utf8.encode(': keepalive\n\n'));
          req.response.add(
            utf8.encode(
              'event: done\ndata: ${jsonEncode({'content': '前半段剧情，后半段无缝接续完成！'})}\n\n',
            ),
          );
          await req.response.flush();
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_fg_1/status') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'taskId': 'tsk_fg_1',
              'messageId': 'msg_a1',
              'branchIndex': 0,
              'finished': false,
              'content': '前半段剧情，',
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_fg_1/abort') {
          abortCalls++;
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
        accessToken: 'tok_fg',
      );
      final controller = ChatSessionController(
        characterId: 'char_fg',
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

      await _waitUntil(() => controller.state.remoteChatId == 'chat_fg_1');
      expect(await controller.sendUserMessage('继续讲故事'), isTrue);
      await _waitUntil(() => !controller.state.isGenerating);

      expect(streamConnCount, 2);
      expect(controller.state.streamError, isNull);
      expect(controller.state.messages.last.content, '前半段剧情，后半段无缝接续完成！');

      // 再验证 dispose 不会发 /abort 误杀服务端后台生成
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(abortCalls, 0);
    });

    test('手机端保存新对话与切世界线后，电脑端探针与回前台自动同步最新进度并接管活跃流', () async {
      var stage = 0; // 0=初始, 1=手机端保存进度+切世界线, 2=手机端正在生成新回复

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        TavernApiClient.instance.clearLocalPlan();
      });

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/api/chats/by-character/char_sync') {
          if (stage == 0) {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'chat': {
                  'id': 'chat_sync_1',
                  'activeWorldlineName': '当前主线',
                  'syncFingerprint': 'fp_v0',
                },
                'messages': [
                  {
                    'id': 'm1',
                    'seq': 1,
                    'role': 'assistant',
                    'branches': ['初始开场白'],
                    'activeBranchIndex': 0,
                  },
                ],
                'activeTask': null,
              }));
          } else if (stage == 1) {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'chat': {
                  'id': 'chat_sync_1',
                  'activeWorldlineName': '手机端海边支线',
                  'syncFingerprint': 'fp_v1',
                },
                'messages': [
                  {
                    'id': 'm1',
                    'seq': 1,
                    'role': 'assistant',
                    'branches': ['初始开场白'],
                    'activeBranchIndex': 0,
                  },
                  {
                    'id': 'm2',
                    'seq': 2,
                    'role': 'user',
                    'branches': ['手机端发出的新进度'],
                    'activeBranchIndex': 0,
                  },
                  {
                    'id': 'm3',
                    'seq': 3,
                    'role': 'assistant',
                    'branches': ['已在手机端完整保存的剧情回复'],
                    'activeBranchIndex': 0,
                  },
                ],
                'activeTask': null,
              }));
          } else {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'chat': {
                  'id': 'chat_sync_1',
                  'activeWorldlineName': '手机端海边支线',
                  'syncFingerprint': 'fp_v2',
                },
                'messages': [
                  {
                    'id': 'm1',
                    'seq': 1,
                    'role': 'assistant',
                    'branches': ['初始开场白'],
                    'activeBranchIndex': 0,
                  },
                  {
                    'id': 'm4',
                    'seq': 4,
                    'role': 'assistant',
                    'branches': ['手机正在生成中...'],
                    'activeBranchIndex': 0,
                    'isStreaming': true,
                  },
                ],
                'activeTask': {
                  'taskId': 'tsk_live_mobile',
                  'messageId': 'm4',
                  'branchIndex': 0,
                  'content': '手机正在生成中...',
                },
              }));
          }
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_sync_1/sync-state') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'chatId': 'chat_sync_1',
              'activeWorldlineName': stage == 0 ? '当前主线' : '手机端海边支线',
              'syncFingerprint': stage == 0 ? 'fp_v0' : (stage == 1 ? 'fp_v1' : 'fp_v2'),
              'activeTask': stage == 2
                  ? {'taskId': 'tsk_live_mobile', 'messageId': 'm4', 'branchIndex': 0}
                  : null,
            }));
          await req.response.close();
          return;
        }
        if (path == '/api/tasks/tsk_live_mobile/stream') {
          req.response.statusCode = 200;
          req.response.headers
              .set('content-type', 'text/event-stream; charset=utf-8');
          req.response.add(
            utf8.encode(
              'event: done\ndata: ${jsonEncode({'content': '跨端实时接管并同步完成！'})}\n\n',
            ),
          );
          await req.response.flush();
          await req.response.close();
          return;
        }
        if (path == '/api/chats/chat_sync_1/group' ||
            path == '/api/chats/chat_sync_1/estimate') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      TavernApiClient.instance.configure(
        baseUrl: 'http://127.0.0.1:${server.port}',
        accessToken: 'tok_sync',
      );
      final pcController = ChatSessionController(
        characterId: 'char_sync',
        signedIn: true,
        characterName: '星野奏',
        userName: '旅人',
        enableStatusBar: false,
        chatRepository: MockChatRepository(),
        openingMessage: '初始开场白',
        initialLocation: '酒馆内室',
        initialAffinity: 60,
        downloadedBooks: const [],
      );
      addTearDown(pcController.dispose);

      // 初始状态：电脑端停留在 1 条消息的主线
      await _waitUntil(() => pcController.state.remoteChatId == 'chat_sync_1');
      expect(pcController.state.messages.length, 1);
      expect(pcController.state.activeWorldlineName, '当前主线');

      // 阶段 1：手机端保存了新对话并切换世界线 -> 电脑端定时探针自动拉取同步
      stage = 1;
      await pcController.checkForRemoteUpdates();
      expect(pcController.state.messages.length, 3);
      expect(pcController.state.messages.last.content, '已在手机端完整保存的剧情回复');
      expect(pcController.state.activeWorldlineName, '手机端海边支线');

      // 阶段 2：手机端正处于后台流式生成中 -> 电脑端恢复前台自动挂接 SSE 实时收尾
      stage = 2;
      pcController.onAppLifecycleChanged(AppLifecycleState.paused);
      pcController.onAppLifecycleChanged(AppLifecycleState.resumed);
      await _waitUntil(
        () =>
            !pcController.state.isGenerating &&
            pcController.state.messages.any((m) => m.content == '跨端实时接管并同步完成！'),
      );
      expect(pcController.state.streamError, isNull);
    });
  });
}
