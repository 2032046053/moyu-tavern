import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/widgets/session_control_drawer.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_controller.dart';
import 'package:tavern_app/features/presets/presentation/preset_controller.dart';
import 'package:tavern_app/features/presets/presentation/preset_manager_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('全局默认预设与异步剧情生图状态回归测试', () {
    test('PresetLibraryController 设置全局默认预设持久化并在删除默认预设时自动回退', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(presetLibraryProvider.notifier);
      expect(container.read(presetLibraryProvider).defaultPresetId,
          'preset_default');

      final created = await notifier.createPreset(
        name: '我的沉浸写实预设',
        description: '测试默认预设持久化',
        cloneFromId: 'preset_default',
      );

      await notifier.setDefaultPreset(created.id);
      expect(
        container.read(presetLibraryProvider).defaultPresetId,
        created.id,
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('moyu_default_preset_id'), created.id);

      // 删除当前默认预设时应自动回退到 preset_default
      await notifier.deletePreset(created.id);
      expect(
        container.read(presetLibraryProvider).defaultPresetId,
        'preset_default',
      );
      expect(prefs.getString('moyu_default_preset_id'), 'preset_default');
    });

    test('ImageGenState 记录分阶段生图状态文案', () {
      const state = ImageGenState(
        generatingMessageIds: {'msg_1'},
        generatingStageByMessageId: {'msg_1': '正在调用 gpt-image-2.6 绘制剧情插画...'},
      );
      expect(state.isGeneratingForMessage('msg_1'), isTrue);
      expect(
        state.stageTextForMessage('msg_1'),
        '正在调用 gpt-image-2.6 绘制剧情插画...',
      );
      expect(state.stageTextForMessage('msg_missing'), isEmpty);
    });

    testWidgets(
      'PresetManagerScreen 在手机(360px)/平板(1024px)/桌面(1280px)零溢出且可点击设为默认预设',
      (WidgetTester tester) async {
        final viewports = <Size>[
          const Size(360, 780),
          const Size(1024, 768),
          const Size(1280, 860),
        ];

        for (final size in viewports) {
          SharedPreferences.setMockInitialValues(<String, Object>{});
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          final container = ProviderContainer();
          await tester.pumpWidget(
            UncontrolledProviderScope(
              key: ValueKey('preset_mgr_scope_$size'),
              container: container,
              child: MaterialApp(
                key: ValueKey('preset_mgr_app_$size'),
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: const PresetManagerScreen(
                  initialPresetId: 'preset_literary',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'PresetManagerScreen overflow at $size',
          );

          final setDefaultBtn = find.byKey(const Key('preset_set_default_btn'));
          expect(setDefaultBtn, findsOneWidget);

          await tester.tap(setDefaultBtn);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            container.read(presetLibraryProvider).defaultPresetId,
            'preset_literary',
          );

          container.dispose();
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );

    testWidgets(
      'SessionControlDrawer 在 306px 右栏展示默认预设星标及一键设为全局默认按钮且零溢出',
      (WidgetTester tester) async {
        const testChar = CharacterCardModel(
          id: 'char_default_preset_test',
          name: '测试旅伴',
          title: '剧场向导',
          tagline: '默认预设回归',
          tags: ['剧情'],
          themeColors: [Color(0xFF1F163D), Color(0xFF12182D)],
          accentColor: Color(0xFFFB7299),
          systemPersona: '温柔的剧场向导。',
          openingMessage: '欢迎来到剧场。',
          lastActiveLabel: '刚刚',
          lastMessagePreview: '欢迎来到剧场。',
          lorebookCount: 1,
          initialLocation: '大厅',
          initialAffinity: 60,
        );

        late WidgetRef capturedRef;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: Scaffold(
                body: SizedBox(
                  width: 306,
                  height: 760,
                  child: Consumer(
                    builder: (context, ref, _) {
                      capturedRef = ref;
                      return const SessionControlDrawer(
                        character: testChar,
                        embedded: true,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 切换到一个超长名称的非默认预设，验证按钮零溢出且点击后更新全局默认预设
        await capturedRef
            .read(chatSessionProvider(testChar.id).notifier)
            .updatePreset(
              'preset_literary',
              presetName: '超长自定义预设名称用于验证三百零六像素右栏完全不会横向溢出',
            );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final btnFinder =
            find.byKey(const Key('drawer_set_default_preset_btn'));
        await tester.scrollUntilVisible(
          btnFinder,
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(btnFinder, findsOneWidget);

        await tester.tap(btnFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          capturedRef.read(presetLibraryProvider).defaultPresetId,
          'preset_literary',
        );
      },
    );
  });
}
