import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/presentation/widgets/styled_message_bubble.dart';
import 'package:tavern_app/features/companion/domain/companion_models.dart';
import 'package:tavern_app/features/companion/presentation/companion_controller.dart';
import 'package:tavern_app/features/companion/presentation/companion_list_view.dart';
import 'package:tavern_app/features/companion/presentation/widgets/companion_voice_bubble.dart';

class _StubCompanionDirectoryController extends CompanionDirectoryController {
  _StubCompanionDirectoryController(this._initial);

  final CompanionDirectoryState _initial;

  @override
  CompanionDirectoryState build() => _initial;

  @override
  Future<void> refresh() async {}
}

void main() {
  group('前端视觉与交互细节回归防线', () {
    test('深浅两套主题均补全 Tooltip、Scrollbar、Divider 与 BottomSheet 高定主题规范', () {
      for (final preset in const [
        TavernThemePreset.starlightOracle,
        TavernThemePreset.bilibiliSakura,
      ]) {
        final theme = buildTavernTheme(preset);
        expect(theme.tooltipTheme.decoration, isA<BoxDecoration>());
        expect(theme.scrollbarTheme.radius, const Radius.circular(999));
        expect(theme.dividerTheme.thickness, closeTo(0.8, 0.01));
        expect(theme.bottomSheetTheme.surfaceTintColor, Colors.transparent);
        expect(theme.popupMenuTheme.surfaceTintColor, Colors.transparent);
        expect(theme.dialogTheme.surfaceTintColor, Colors.transparent);
      }
    });

    test('伴侣气泡文字高对比护航：樱花粉/落霞珊瑚用清晰白字，奶油白用深炭字', () {
      final darkTokens = buildTavernTheme(
        TavernThemePreset.starlightOracle,
      ).extension<TavernThemeTokens>()!;

      // 樱花奶芙「我的气泡」(#FB7299 -> #F472B6)：中明度彩泡应走高对比纯白字
      final sakuraUserLook = TavernStyledBubbleContainer.resolveTextLook(
        style: ChatBubbleStylePreset.sakuraVelvet.userBubble,
        isUser: true,
        accentColor: const Color(0xFFFB7299),
        tokens: darkTokens,
        companionMode: true,
      );
      expect(sakuraUserLook.isLightBubble, isFalse);
      expect(
        sakuraUserLook.textColorOverride!.computeLuminance(),
        greaterThan(0.85),
      );

      // 奶油半透「角色气泡」(#FFFBF7)：浅色奶泡应走深炭字
      final creamAiLook = TavernStyledBubbleContainer.resolveTextLook(
        style: ChatBubbleStylePreset.creamCompanion.aiBubble,
        isUser: false,
        accentColor: const Color(0xFFFB7299),
        tokens: darkTokens,
        companionMode: true,
      );
      expect(creamAiLook.isLightBubble, isTrue);
      expect(
        creamAiLook.textColorOverride!.computeLuminance(),
        lessThan(0.15),
      );
    });

    testWidgets(
      '360px 极窄手机屏伴侣通讯录：超长昵称、管理模式切换与搜索空状态重置均零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final longNameFriend = CompanionFriendModel(
          id: 'cmp_long_name',
          characterId: 'char_long_name',
          characterName: '维多利亚·阿什沃斯·星穹观测者',
          characterTitle: '星穹首席观测者',
          accentColor: const Color(0xFFFB7299),
          portraitUrl: '',
          statusText: '在星穹露台等你回来',
          moodEmoji: '🌸',
          isPinned: true,
          daysTogether: 128,
          lastMessagePreview: '今晚的月色很温柔，要不要一起去露台吹吹风顺便聊聊天？',
          lastMessageAt: DateTime.now().subtract(const Duration(minutes: 12)),
          hasTavernMemory: true,
        );

        final container = ProviderContainer(
          overrides: [
            companionDirectoryProvider.overrideWith(
              () => _StubCompanionDirectoryController(
                CompanionDirectoryState(
                  companions: [longNameFriend],
                  isLoading: false,
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
              home: const Scaffold(body: CompanionListView()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('维多利亚'), findsOneWidget);

        // 切换「管理」模式，确认按钮变宽后顶行仍零溢出
        await tester.tap(find.byKey(const Key('companion_manage_toggle_btn')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('完成'), findsOneWidget);

        // 切回正常模式后搜索不存在关键词，展示空状态并可一键清空
        await tester.tap(find.byKey(const Key('companion_manage_toggle_btn')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, '不存在的角色关键字');
        await tester.pumpAndSettle();
        expect(find.textContaining('未找到匹配'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('清空搜索条件'));
        await tester.pumpAndSettle();
        expect(find.textContaining('维多利亚'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '伴侣语音气泡在窄容器(180px)下零溢出且可丝滑展开/收起转文字',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: Center(
                child: SizedBox(
                  width: 180,
                  child: CompanionVoiceBubble(
                    messageId: 'voice_narrow_1',
                    characterId: 'char_1',
                    audioUrl: '',
                    durationSec: 45,
                    transcript: '今天的风很轻，记得早点休息，明天见呀。',
                    accentColor: Color(0xFFFB7299),
                    textColor: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('转文字'));
        await tester.pumpAndSettle();
        expect(find.text('今天的风很轻，记得早点休息，明天见呀。'), findsOneWidget);
        expect(find.text('收起'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
