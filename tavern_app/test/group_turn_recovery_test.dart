import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/features/chat/data/mock_chat_repository.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';

void main() {
  test('群聊断流、报错和取消后重新生成不会带出旧队列，成功时按顺序接力', () async {
    final speakers = <String>[];
    var event = '';
    var task = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/stream')) return http.Response(event, 200);
      if (path.endsWith('/group')) return http.Response('{}', 200);
      if (path.contains('/by-character/')) {
        return http.Response('{"chat":{"id":"test"}}', 200);
      }
      final group = path.endsWith('/group/turn');
      final body = jsonDecode(request.body) as Map;
      final mentions = body['mentionedCharacterIds'] as List? ?? [];
      if (group) speakers.add(mentions.isEmpty ? 'A' : mentions.single);
      task++;
      return http.Response(jsonEncode({
        'taskId': 't$task',
        'assistantMessage': {'id': 'm$task', 'branches': ['']},
        if (group && mentions.isEmpty) 'remainingSpeakerIds': ['B', 'C'],
      }), 200);
    });

    await http.runWithClient(() async {
      final api = TavernApiClient.instance;
      api.configure(baseUrl: 'https://test.invalid', accessToken: 'test');
      final controller = ChatSessionController(
        characterId: 'A',
        characterName: 'A',
        userName: '玩家',
        enableStatusBar: false,
        chatRepository: MockChatRepository(),
        openingMessage: '你好',
        initialLocation: '酒馆',
        initialAffinity: 0,
        downloadedBooks: const [],
      );
      addTearDown(() {
        controller.dispose();
        api.clearLocalPlan();
      });
      await pumpEventQueue();
      const done = 'event: done\ndata: {"content":"ok"}\n\n';
      for (final terminal in [
        '',
        'event: error\ndata: {"message":"failed"}\n\n',
        'event: done\ndata: {"aborted":true}\n\n',
      ]) {
        speakers.clear();
        event = terminal;
        expect(await controller.sendGroupTurn(content: 'hello'), isTrue);
        await pumpEventQueue();
        event = done;
        expect(await controller.regenerateLastAssistantMessage(), isTrue);
        await pumpEventQueue();
        expect(speakers, ['A']);
      }

      speakers.clear();
      expect(await controller.sendGroupTurn(content: 'hello'), isTrue);
      await pumpEventQueue();
      expect(speakers, ['A', 'B', 'C']);
    }, () => client);
  });
}
