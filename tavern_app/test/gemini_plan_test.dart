import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/core/platform/agy_provision.dart';
import 'package:tavern_app/core/platform/local_subscription_service.dart';
import 'package:tavern_app/core/platform/plan_window.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/shared/widgets/subscription_quota_pill.dart';

void main() {
  group('Windows 本机订阅通道（原客户端直连）回归测试', () {
    tearDown(() {
      TavernApiClient.instance.clearLocalPlan();
      localSubscriptionManager.disconnect();
      QuotaPillPrefsStore.instance.resetForTest();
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
      expect(
        stripPartialLocalStatusForDisplay(
          r'\n\n\n\n<current_event>\n当前主线任务: MQ.Ⅱ\n</current_event>\n<progress>\nPG.183',
        ),
        '',
      );
      expect(
        stripPartialLocalStatusForDisplay(
          '她轻声推开木门。\n<current_event>\n当前主线任务: MQ.Ⅱ\n</current_event>',
        ),
        '她轻声推开木门。',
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

    test('QuotaPillPrefs 颜色/透明度/位置序列化与贴边吸附计算正确', () {
      final prefs = QuotaPillPrefs.fromJson({
        'moveMode': 'snapEdge',
        'dockAnchor': 'bottomRight',
        'xFraction': 0.82,
        'yFraction': 0.45,
        'hasCustomPosition': true,
        'colorValue': 0xFFFCE7F3,
        'opacity': 0.62,
        'compact': true,
      });
      expect(prefs.moveMode, QuotaPillMoveMode.snapEdge);
      expect(prefs.dockAnchor, QuotaPillDockAnchor.bottomRight);
      expect(prefs.colorValue, 0xFFFCE7F3);
      expect(prefs.opacity, closeTo(0.62, 0.001));
      expect(prefs.compact, isTrue);

      final snapped = QuotaPillPrefs.snapFractionsToNearestEdge(
        xFraction: 0.88,
        yFraction: 0.42,
      );
      expect(snapped.xFraction, 1.0);
      expect(snapped.yFraction, closeTo(0.42, 0.001));

      // 宽屏默认停靠顶栏右侧空白区（1280 - 210 - 214 = 856，完全避开搜索框与右侧置顶按钮）
      final titleBarPos = QuotaPillPrefs.defaults.resolveOffset(
        viewport: const Size(1280, 760),
        pillSize: const Size(210, 28),
        isFullscreen: false,
        titleBarHeight: 40,
      );
      expect(titleBarPos.dx, closeTo(856.0, 1.0));
      expect(titleBarPos.dy, closeTo(6.0, 1.0));
    });

    testWidgets('SubscriptionQuotaPillOverlay 零 Navigator 环境下可点击自定义颜色/透明度/移动方式且不报错',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const m1 = LocalSubscriptionModel(
        id: 'gemini-4-neon-high',
        name: 'Gemini 4 Neon (High)',
      );
      localSubscriptionManager.activateGemini(
        m1,
        allModels: const [m1],
        quota: const {
          'remaining_5h_fraction': 0.88,
          'remaining_weekly_fraction': 0.75,
        },
      );

      // 刻意通过 MaterialApp.builder 挂载，与真实 DesktopWindowChromeShell 一致（有 Theme/Localizations 但无 Navigator/Overlay）
      addTearDown(QuotaPillPrefsStore.instance.resetForTest);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          builder: (context, _) => const Stack(
            children: [
              Positioned.fill(
                child: SubscriptionQuotaPillOverlay(
                  isFullscreen: false,
                  titleBarHeight: 40,
                ),
              ),
            ],
          ),
          home: const SizedBox.shrink(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('subscription_quota_pill')), findsOneWidget);

      // 点击胶囊呼出自定义面板
      await tester.tap(find.byKey(const Key('subscription_quota_pill')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('quota_pill_customizer_panel')), findsOneWidget);

      // 切换颜色为樱粉琉璃
      await tester.tap(find.byKey(const Key('quota_color_4294764531')));
      await tester.pumpAndSettle();
      expect(QuotaPillPrefsStore.instance.prefs.colorValue, 0xFFFCE7F3);

      // 切换移动方式为固定停靠并选右下角
      await tester.tap(find.byKey(const Key('quota_move_mode_dockPreset')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quota_anchor_bottomRight')));
      await tester.pumpAndSettle();
      expect(QuotaPillPrefsStore.instance.prefs.moveMode,
          QuotaPillMoveMode.dockPreset);
      expect(QuotaPillPrefsStore.instance.prefs.dockAnchor,
          QuotaPillDockAnchor.bottomRight);

      // 开启精简胶囊显示
      expect(find.byKey(const Key('quota_hue_slider')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('quota_compact_switch')));
      await tester.tap(find.byKey(const Key('quota_compact_switch')));
      await tester.pumpAndSettle();
      expect(QuotaPillPrefsStore.instance.prefs.compact, isTrue);
      expect(find.text('5h 88%'), findsOneWidget);
      expect(find.text('周 75%'), findsOneWidget);

      // 切换为迷你呼吸圆点模式
      await tester.ensureVisible(find.byKey(const Key('quota_collapse_switch')));
      await tester.tap(find.byKey(const Key('quota_collapse_switch')));
      await tester.pumpAndSettle();
      expect(QuotaPillPrefsStore.instance.prefs.collapsed, isTrue);
      expect(find.text('5h 88%'), findsNothing);
      // 等待 180ms 防抖落盘计时器自然触发，确保无残留 Timer
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
    });

    test('activateChatGpt refuses to activate stale catalog when bridge is not live', () {
      localSubscriptionManager.disconnect();
      final activated = localSubscriptionManager.activateChatGpt(
        const LocalSubscriptionModel(id: 'gpt-6.3-astra', name: 'GPT-6.3 Astra'),
        allModels: const [
          LocalSubscriptionModel(id: 'gpt-6.3-astra', name: 'GPT-6.3 Astra'),
        ],
      );
      expect(activated, isFalse);
      expect(localSubscriptionManager.state.isActive, isFalse);
    });

    test('订阅满载文案识别与智能备用低负载模型推荐', () {
      expect(
        isSubscriptionCapacityErrorText(
          'Selected model is at capacity. Please try a different model.',
        ),
        isTrue,
      );
      expect(
        isSubscriptionCapacityErrorText('ChatGPT 所选模型当前算力满载（HTTP 503）'),
        isTrue,
      );
      expect(
        isSubscriptionCapacityErrorText('Gemini RESOURCE_EXHAUSTED'),
        isTrue,
      );
      expect(isSubscriptionCapacityErrorText('登录凭据已失效'), isFalse);

      const luna = LocalSubscriptionModel(id: 'gpt-6-luna', name: 'GPT-6 Luna');
      const sol62 = LocalSubscriptionModel(id: 'gpt-6.2-sol', name: 'GPT-6.2 Sol');
      const terra = LocalSubscriptionModel(id: 'gpt-6.1-terra', name: 'GPT-6.1 Terra');

      const state = LocalSubscriptionState(
        kind: LocalSubscriptionKind.chatgpt,
        activeModel: luna,
        models: [sol62, luna, terra],
      );
      final fallback = state.suggestFallbackModel();
      expect(fallback?.id, 'gpt-6.1-terra');

      const singleState = LocalSubscriptionState(
        kind: LocalSubscriptionKind.chatgpt,
        activeModel: luna,
        models: [luna],
      );
      expect(singleState.suggestFallbackModel(), isNull);
    });
  });
}
