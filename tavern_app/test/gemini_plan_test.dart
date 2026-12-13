import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/core/platform/agy_provision.dart';
import 'package:tavern_app/core/platform/plan_window.dart';
import 'package:tavern_app/shared/widgets/subscription_quota_pill.dart';

void main() {
  group('Windows 本机订阅通道修复回归测试', () {
    tearDown(() {
      TavernApiClient.instance.clearLocalPlan();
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

    testWidgets('SubscriptionQuotaPill 仅在 Gemini 本机模式下展示额度胶囊', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: const Scaffold(body: SubscriptionQuotaPill()),
        ),
      );
      expect(find.byKey(const Key('subscription_quota_pill')), findsNothing);

      TavernApiClient.instance.startLocalGeminiPlan(
        18080,
        'ticket',
        'gemini-4-neon-high',
        {'remaining_5h_fraction': 0.86, 'remaining_weekly_fraction': 0.80},
      );

      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: const Scaffold(body: SubscriptionQuotaPill()),
        ),
      );
      expect(find.byKey(const Key('subscription_quota_pill')), findsOneWidget);
      expect(find.text('5 小时剩余 86%'), findsOneWidget);
      expect(find.text('周额度剩余 80%'), findsOneWidget);
    });
  });
}
