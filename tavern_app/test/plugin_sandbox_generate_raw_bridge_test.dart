import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view_io.dart';

void main() {
  group('插件沙盒本机订阅 generateRaw 桥接与思考链剥离回归测试', () {
    test('llm_generate_raw 桥接消息能正确路由至宿主处理回调', () {
      Map<String, dynamic>? captured;
      final rawMsg = jsonEncode(<String, dynamic>{
        'source': 'moyu_plugin_sandbox',
        'pluginId': 'plg_nde',
        'type': 'llm_generate_raw',
        'payload': <String, dynamic>{
          'requestId': 'raw_12345',
          'messages': <Map<String, String>>[
            {'role': 'system', 'content': '你是导演引擎'},
            {'role': 'user', 'content': '请推进世界绘卷'},
          ],
          'maxTokens': 1024,
          'stripThinking': true,
        },
      });

      dispatchSandboxBridgeMessageForTest(
        rawMsg,
        onLocalLlmGenerateRaw: (payload) => captured = payload,
      );

      expect(captured, isNotNull);
      expect(captured!['requestId'], 'raw_12345');
      expect((captured!['messages'] as List).length, 2);
      expect(captured!['maxTokens'], 1024);
    });

    test('剥离推理模型 <think> 标签后保留纯 JSON 正文，纯思考内容安全回退', () {
      const withThink =
          '<think>分析人物动机与冲突节奏...</think>\n{"scene":"雨夜酒馆","ok":true}';
      expect(
        stripPluginSandboxThinkingForTest(withThink),
        '{"scene":"雨夜酒馆","ok":true}',
      );

      const unclosedAfterBody = '{"ok":true}\n<think>尾部残余思考';
      expect(
        stripPluginSandboxThinkingForTest(unclosedAfterBody),
        '{"ok":true}',
      );

      const onlyThink = '<think>仅有思考无正文</think>';
      expect(
        stripPluginSandboxThinkingForTest(onlyThink),
        '<think>仅有思考无正文</think>',
      );
    });
  });
}
