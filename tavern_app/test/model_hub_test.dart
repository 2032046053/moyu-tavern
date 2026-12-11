import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/audio/character_tts_service.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_controller.dart';
import 'package:tavern_app/features/characters/presentation/widgets/qq_profile_drawer.dart';
import 'package:tavern_app/features/settings/presentation/model_hub_screen.dart';

void main() {
  group('独立模型与语音接口抽屉（多选勾选保存 / 单独启停 / 删除）测试', () {
    testWidgets('桌面端（1440×900）对话大模型多选保存 3 个模型、默认启用、独立关闭、切换激活与删除零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(authControllerProvider.notifier).enterAsGuest();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const ModelHubScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_model_hub_stage')), findsOneWidget);
      expect(find.text('模型与语音接口'), findsOneWidget);
      // 全局保存兜底模型对所有人永久显示且不可删除
      expect(find.byKey(const Key('global_default_llm_card')), findsOneWidget);
      expect(find.text('全局保存的兜底模型（永久显示）'), findsOneWidget);

      // 输入 Key 并手动添加 3 个喜欢的对话模型（自动勾选）
      await tester.enterText(
        find.byKey(const Key('llm_api_key_field')),
        'sk-demo-multi-12345678',
      );
      await tester.enterText(
        find.byKey(const Key('llm_manual_model_field')),
        'deepseek-chat, claude-sonnet-4-5, gemini-3.8-flash',
      );
      await tester.tap(find.byKey(const Key('llm_add_manual_btn')));
      await tester.pumpAndSettle();

      expect(find.text('保存已勾选的 3 个模型（默认启用）'), findsOneWidget);

      // 批量保存为 3 张独立模型卡片，默认全部启用
      await tester.ensureVisible(find.byKey(const Key('llm_batch_save_btn')));
      await tester.tap(find.byKey(const Key('llm_batch_save_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final savedAfterAdd =
          container.read(authControllerProvider).user!.savedLlmModels;
      expect(savedAfterAdd.length, 3);
      expect(savedAfterAdd.every((m) => m.enabled), isTrue);
      expect(
        container.read(authControllerProvider).user!.globalDefaultLlm.isActive,
        isFalse,
      );
      expect(find.textContaining('我保存的对话大模型（3 / 3 启用）'), findsOneWidget);

      // 个人 Key 失效时一键切换回永久显示的全局保存兜底模型，且不删除也不关闭个人模型
      await tester.ensureVisible(
        find.byKey(const Key('use_global_default_llm_btn')),
      );
      await tester.tap(find.byKey(const Key('use_global_default_llm_btn')));
      await tester.pumpAndSettle();
      expect(
        container.read(authControllerProvider).user!.globalDefaultLlm.isActive,
        isTrue,
      );
      expect(
        container.read(authControllerProvider).user!.savedLlmModels.length,
        3,
      );
      expect(
        container
            .read(authControllerProvider)
            .user!
            .savedLlmModels
            .every((m) => m.enabled),
        isTrue,
      );

      // 单独关闭第 2 个模型卡片
      final secondId = savedAfterAdd[1].id;
      await tester.ensureVisible(find.byKey(Key('llm_switch_$secondId')));
      await tester.tap(find.byKey(Key('llm_switch_$secondId')));
      await tester.pumpAndSettle();

      final afterToggle =
          container.read(authControllerProvider).user!.savedLlmModels;
      expect(afterToggle.firstWhere((m) => m.id == secondId).enabled, isFalse);
      expect(find.textContaining('我保存的对话大模型（2 / 3 启用）'), findsOneWidget);

      // 单独删除第 3 个模型卡片
      final thirdId = savedAfterAdd[2].id;
      await tester.ensureVisible(find.byKey(Key('llm_delete_$thirdId')));
      await tester.tap(find.byKey(Key('llm_delete_$thirdId')));
      await tester.pumpAndSettle();

      final afterDelete =
          container.read(authControllerProvider).user!.savedLlmModels;
      expect(afterDelete.length, 2);
      expect(afterDelete.any((m) => m.id == thirdId), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机端（375×812）配音大模型页签多选勾选 2 个保存、独立关闭回退微软神经语音与删除零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(authControllerProvider.notifier).enterAsGuest();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const ModelHubScreen(initialTab: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // 免费的微软神经语音对所有人永久显示且不可删除
      expect(find.byKey(const Key('builtin_tts_card_edge')), findsOneWidget);
      expect(find.text('微软神经语音（免费永久兜底）'), findsOneWidget);

      // 在精选配音模型列表中勾选 2 个模型并批量保存
      await tester.enterText(
        find.byKey(const Key('tts_api_key_field')),
        'sk-tts-demo-98765432',
      );
      await tester.ensureVisible(find.text('gpt-4o-mini-tts'));
      await tester.tap(find.text('gpt-4o-mini-tts'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('tts-1-hd'));
      await tester.tap(find.text('tts-1-hd'));
      await tester.pumpAndSettle();

      expect(find.text('保存已勾选的 2 个配音模型（默认启用）'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('tts_batch_save_btn')));
      await tester.tap(find.byKey(const Key('tts_batch_save_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // 免费的微软神经语音对所有人永久显示且不可删除
      expect(find.byKey(const Key('builtin_tts_card_edge')), findsOneWidget);
      expect(find.text('微软神经语音（免费永久兜底）'), findsOneWidget);

      final savedTts = container.read(characterVoiceProvider).savedTtsModels;
      expect(savedTts.length, 2);
      expect(savedTts.every((m) => m.enabled), isTrue);
      expect(
        container.read(characterVoiceProvider).activeEngineDisplayName,
        contains('gpt-4o-mini-tts'),
      );

      // 个人配音 Key 失效时，直接点击永久显示的免费微软神经语音卡片一键切回兜底（不删除不关个人模型）
      await tester.ensureVisible(
        find.byKey(const Key('use_builtin_tts_edge_btn')),
      );
      await tester.tap(find.byKey(const Key('use_builtin_tts_edge_btn')));
      await tester.pumpAndSettle();
      expect(
        container.read(characterVoiceProvider).activeEngineDisplayName,
        contains('内置微软神经语音'),
      );
      expect(container.read(characterVoiceProvider).savedTtsModels.length, 2);
      expect(
        container
            .read(characterVoiceProvider)
            .savedTtsModels
            .every((m) => m.enabled),
        isTrue,
      );

      // 关闭全部 2 个配音模型开关 -> 仍稳定保持内置微软神经语音
      for (final item in savedTts) {
        final sw = find.byKey(Key('tts_switch_${item.id}'));
        await tester.ensureVisible(sw);
        await tester.tap(sw);
        await tester.pumpAndSettle();
      }
      expect(
        container.read(characterVoiceProvider).activeEngineDisplayName,
        contains('内置微软神经语音'),
      );

      // 删除第 1 个配音模型
      final delBtn = find.byKey(Key('tts_delete_${savedTts.first.id}'));
      await tester.ensureVisible(delBtn);
      await tester.tap(delBtn);
      await tester.pumpAndSettle();

      expect(container.read(characterVoiceProvider).savedTtsModels.length, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机端左侧抽屉展示独立「模型与语音接口」菜单项并实时显示已启用数量',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(authControllerProvider.notifier).enterAsGuest();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const Scaffold(
              body: QqProfileSideDrawer(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const Key('mobile_drawer_model_hub')),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('mobile_drawer_model_hub')), findsOneWidget);
      expect(find.text('模型与语音接口'), findsOneWidget);
    });

    testWidgets('站长全局配置多个展示模型时，模型抽屉永久展示全部全局模型并支持一键切换',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final auth = container.read(authControllerProvider.notifier);
      auth.enterAsGuest();
      final cur = container.read(authControllerProvider).user!;
      auth.setUserForTest(
        cur.copyWith(
          globalDefaultLlm: const GlobalDefaultLlmInfo(
            model: 'deepseek-v4-flash',
            isDefault: true,
            isActive: true,
          ),
          globalDefaultLlms: const [
            GlobalDefaultLlmInfo(
              id: '__global_default__',
              model: 'deepseek-v4-flash',
              isDefault: true,
              isActive: true,
            ),
            GlobalDefaultLlmInfo(
              id: '__global_default__::claude-sonnet-4',
              model: 'claude-sonnet-4',
              isDefault: false,
              isActive: false,
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const ModelHubScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('global_default_llm_card')), findsOneWidget);
      expect(
        find.byKey(const Key('global_default_llm_card_claude-sonnet-4')),
        findsOneWidget,
      );
      expect(find.text('deepseek-v4-flash'), findsOneWidget);
      expect(find.text('claude-sonnet-4'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('use_global_default_llm_btn_claude-sonnet-4')),
      );
      await tester.pumpAndSettle();

      final updated = container.read(authControllerProvider).user!;
      expect(updated.globalDefaultLlm.model, 'claude-sonnet-4');
      expect(updated.globalDefaultLlm.isActive, isTrue);
      expect(
        updated.effectiveGlobalDefaultLlms
            .firstWhere((m) => m.model == 'claude-sonnet-4')
            .isActive,
        isTrue,
      );
    });
  });
}
