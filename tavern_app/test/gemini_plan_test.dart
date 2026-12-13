import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/core/platform/agy_provision.dart';
import 'package:tavern_app/core/platform/local_subscription_service.dart';
import 'package:tavern_app/core/platform/plan_window.dart';
import 'package:tavern_app/shared/widgets/subscription_quota_pill.dart';

void main() {
  group('Windows 本机订阅通道（原客户端直连）回归测试', () {
    tearDown(() {
      TavernApiClient.instance.clearLocalPlan();
      localSubscriptionManager.disconnect();
    });

    test('resolvePlanWorkerExecutablePath 正确指向各自 PyInstaller onedir 子目录', () {
      final sep = Platform.pathSeparator;
      final geminiExe = resolvePlanWorkerExecutablePath(
        'C:${sep}MoyuTavern',
        isGemini: true,
      );
      final chatGptExe = resolvePlanWorkerExecutablePath(
        'C:${sep}MoyuTavern$sep',
        isGemini: false,
      );

      expect(geminiExe, 'C:${sep}MoyuTavern${sep}MoyuGemini${sep}MoyuGemini.exe');
      expect(chatGptExe, 'C:${sep}MoyuTavern${sep}MoyuPlan${sep}MoyuPlan.exe');
    });

    test('原客户端内纯函数解析 agy 模型列表、额度 JSON、提示词组装与流式状态栏剥离', () {
      final models = parseAgyModelsOutput(
        'Fetching available models...\n'
        'gemini-4-neon-high\tGemini 4 Neon (High)\n'
        'claude-opus-5-5-high\tClaude Opus 5.5 (High)\n',
      );
      expect(models.length, 2);
      expect(models[0].id, 'gemini-4-neon-high');
      expect(models[0].name, 'Gemini 4 Neon (High)');
      expect(models[0].inferredContextTokens, 1000000);
      expect(models[1].inferredContextTokens, 200000);

      final usage = normalizeAgyUsageJson({
        'command': {
          'data': {
            'groups': [
              {
                'buckets': [
                  {'window': 'weekly', 'remaining_fraction': 0.8},
                  {'window': '5h', 'remaining_fraction': 0.86},
                ],
              },
            ],
          },
        },
      });
      expect(usage['remaining_5h_fraction'], closeTo(0.86, 0.001));
      expect(usage['remaining_weekly_fraction'], closeTo(0.8, 0.001));

      final prompt = buildLocalAgyPrompt([
        {'role': 'system', 'content': '角色设定'},
        {'role': 'user', 'content': '早安'},
      ]);
      expect(prompt, contains('[System Instructions]\n角色设定'));
      expect(prompt, contains('User: 早安'));
      expect(prompt, endsWith('Assistant:'));

      expect(
        stripPartialLocalStatusForDisplay('她轻笑了一声。\n<status>{"affinity": 7'),
        '她轻笑了一声。',
      );
      expect(
        stripPartialLocalStatusForDisplay('她轻笑了一声。\n<status>{"a":1}</status>'),
        '她轻笑了一声。',
      );
    });

    test('TavernApiClient 在 Gemini 本机模式下正确切换 planKind 与 accessToken', () {
      final api = TavernApiClient.instance;
      expect(api.planKind, isNull);

      api.startLocalGeminiPlan(
        18080,
        'gemini-local-ticket',
        'gemini-4-neon-high',
        {'remaining_5h_fraction': 0.86, 'remaining_weekly_fraction': 0.8},
      );

      expect(api.planKind, 'gemini');
      expect(api.planModel, isNull);
      expect(api.geminiModel, 'gemini-4-neon-high');
      expect(api.baseUrl, 'http://127.0.0.1:18080');
      expect(api.accessToken, 'gemini-local-ticket');

      api.startLocalPlan(18081, 'chatgpt-ticket', 'gpt-5');
      expect(api.planKind, 'chatgpt');
      expect(api.geminiModel, isNull);
      expect(api.planModel, 'gpt-5');
    });

    test('AgyManifest.parse 正确解析与拦截缺字段清单', () {
      final valid = AgyManifest.parse({
        'version': '1.5.30',
        'url': 'https://example.invalid/agy.exe',
        'sha512': 'abcd1234',
      });
      expect(valid, isNotNull);
      expect(valid!.version, '1.5.30');

      expect(
        AgyManifest.parse({'version': '1.5.30', 'url': '', 'sha512': 'abcd'}),
        isNull,
      );
    });

    testWidgets('SubscriptionQuotaPill 响应原客户端直连 Gemini 订阅状态实时显隐',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SubscriptionQuotaPill())),
      );
      expect(find.byKey(const Key('subscription_quota_pill')), findsNothing);

      const m1 = LocalSubscriptionModel(
        id: 'gemini-4-neon-high',
        name: 'Gemini 4 Neon (High)',
      );
      localSubscriptionManager.activateGemini(
        m1,
        allModels: const [m1],
        quota: const {
          'remaining_5h_fraction': 0.86,
          'remaining_weekly_fraction': 0.80,
        },
      );
      await tester.pump();

      expect(find.byKey(const Key('subscription_quota_pill')), findsOneWidget);
      expect(find.text('5 小时剩余 86%'), findsOneWidget);
      expect(find.text('周额度剩余 80%'), findsOneWidget);

      localSubscriptionManager.disconnect();
      await tester.pump();
      expect(find.byKey(const Key('subscription_quota_pill')), findsNothing);
    });
  });
}
