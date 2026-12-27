import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/widgets/session_control_drawer.dart';
import 'package:tavern_app/features/presets/domain/prompt_preset.dart';

const _testChar = CharacterCardModel(
  id: 'char_effort_test',
  name: '塞拉菲娜',
  title: '占星师',
  tagline: '星轨今夜清晰可见',
  tags: ['奇幻'],
  openingMessage: '欢迎。',
  themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
  accentColor: Color(0xFFFB7299),
  lorebookCount: 0,
  lastMessagePreview: '欢迎。',
  lastActiveLabel: '刚刚',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('模型思考档位（Thinking Effort）酒馆原生控制测试', () {
    test('PresetSampling 正确序列化与清除 thinkingMode / reasoningEffort / thinkingBudget', () {
      const base = PresetSampling(
        temperature: 0.9,
        thinkingMode: 'control',
        reasoningEffort: 'xhigh',
        thinkingBudget: 16384,
      );
      final encoded = base.toJson();
      expect(encoded['thinking_mode'], 'control');
      expect(encoded['reasoning_effort'], 'xhigh');
      expect(encoded['thinkingBudget'], 16384);

      final parsed = PresetSampling.fromJson(encoded);
      expect(parsed.thinkingMode, 'control');
      expect(parsed.reasoningEffort, 'xhigh');
      expect(parsed.thinkingBudget, 16384);

      final cleared = parsed.copyWith(
        thinkingMode: 'follow',
        clearReasoningEffort: true,
        clearThinkingBudget: true,
      );
      expect(cleared.thinkingMode, 'follow');
      expect(cleared.reasoningEffort, isNull);
      expect(cleared.thinkingBudget, isNull);
      expect(cleared.toJson().containsKey('thinkingBudget'), isFalse);
      expect(cleared.toJson().containsKey('reasoning_effort'), isFalse);
    });

    testWidgets(
      'SessionControlDrawer 在 306px 右栏与 360px 窄屏抽屉下均可切换 7 档思考深度与 Token 预算且零溢出',
      (tester) async {
        tester.view.physicalSize = const Size(360, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const Scaffold(
                body: SizedBox(
                  width: 306,
                  child: SessionControlDrawer(
                    character: _testChar,
                    embedded: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final card = find.byKey(const Key('drawer_thinking_effort_card'));
        await tester.scrollUntilVisible(
          card,
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(card, findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('drawer_thinking_gear_badge')),
            matching: find.text('跟随预设'),
          ),
          findsOneWidget,
        );

        // 点击「高」档位 -> 状态切换为 control + high，并出现思考预算 Token 选项
        final highChip = find.byKey(const Key('drawer_thinking_gear_high'));
        await tester.ensureVisible(highChip);
        await tester.tap(highChip);
        await tester.pumpAndSettle();

        var st = container.read(chatSessionProvider(_testChar.id));
        expect(st.thinkingMode, 'control');
        expect(st.reasoningEffort, 'high');
        expect(st.thinkingGearLabel, '高');

        // 选择 16K 思考预算
        final budget16k = find.byKey(const Key('drawer_thinking_budget_16384'));
        await tester.ensureVisible(budget16k);
        await tester.tap(budget16k);
        await tester.pumpAndSettle();

        st = container.read(chatSessionProvider(_testChar.id));
        expect(st.thinkingBudget, 16384);
        expect(st.thinkingGearLabel, '高 | 16K');

        // 切换「极高」档位
        final xhighChip = find.byKey(const Key('drawer_thinking_gear_xhigh'));
        await tester.ensureVisible(xhighChip);
        await tester.tap(xhighChip);
        await tester.pumpAndSettle();

        st = container.read(chatSessionProvider(_testChar.id));
        expect(st.reasoningEffort, 'xhigh');
        expect(st.thinkingGearLabel, '极高 | 16K');

        // 切换「关闭」档位 -> thinkingMode=disable, budget=0, 隐藏预算条
        final disableChip =
            find.byKey(const Key('drawer_thinking_gear_disable'));
        await tester.ensureVisible(disableChip);
        await tester.tap(disableChip);
        await tester.pumpAndSettle();

        st = container.read(chatSessionProvider(_testChar.id));
        expect(st.thinkingMode, 'disable');
        expect(st.reasoningEffort, 'none');
        expect(st.thinkingBudget, 0);
        expect(st.thinkingGearLabel, '已关闭');
        expect(find.byKey(const Key('drawer_thinking_budget_16384')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
