import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view_io.dart';

void main() {
  group('插件沙盒思考标签清洗与桥接事件兼容', () {
    test('应剥离 <think>/<thinking>/<thought>/<reasoning> 完整与未闭合标签', () {
      expect(
        stripPluginSandboxThinkingForTest(
          '<think>内部思考</think>{"status":"ok"}',
        ),
        '{"status":"ok"}',
      );
      expect(
        stripPluginSandboxThinkingForTest(
          '<thinking>step 1\nstep 2</thinking>\n{"scene":"rain"}',
        ),
        '{"scene":"rain"}',
      );
      expect(
        stripPluginSandboxThinkingForTest(
          '<thought>check</thought>  剧情结果',
        ),
        '剧情结果',
      );
      expect(
        stripPluginSandboxThinkingForTest(
          '<reasoning>chain</reasoning>纯正文',
        ),
        '纯正文',
      );
      expect(
        stripPluginSandboxThinkingForTest(
          '正文内容<thinking>未闭合推理...',
        ),
        '正文内容',
      );
    });

    test('桥接分发应正确传递 llm_generate_raw 与 slash_command 且忽略非沙盒来源', () {
      Map<String, dynamic>? capturedRaw;
      String? capturedCmd;

      dispatchSandboxBridgeMessageForTest(
        jsonEncode(<String, dynamic>{
          'source': 'other_origin',
          'type': 'slash_command',
          'payload': <String, dynamic>{'command': '/send fake'},
        }),
        onSlashCommand: (c) => capturedCmd = c,
      );
      expect(capturedCmd, isNull);

      dispatchSandboxBridgeMessageForTest(
        jsonEncode(<String, dynamic>{
          'source': 'moyu_plugin_sandbox',
          'type': 'llm_generate_raw',
          'payload': <String, dynamic>{
            'requestId': 'req_42',
            'messages': <Map<String, String>>[
              <String, String>{'role': 'user', 'content': 'ping'},
            ],
          },
        }),
        onLocalLlmGenerateRaw: (p) => capturedRaw = p,
      );
      expect(capturedRaw?['requestId'], 'req_42');

      dispatchSandboxBridgeMessageForTest(
        jsonEncode(<String, dynamic>{
          'source': 'moyu_plugin_sandbox',
          'type': 'slash_command',
          'payload': <String, dynamic>{'command': '  /send hello  '},
        }),
        onSlashCommand: (c) => capturedCmd = c,
      );
      expect(capturedCmd, '/send hello');
    });
  });
}
