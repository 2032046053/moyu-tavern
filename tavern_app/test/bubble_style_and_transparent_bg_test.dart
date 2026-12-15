import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/chat/presentation/widgets/styled_message_bubble.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';

void main() {
  group('可自定义消息气泡与 0% 透明清晰立绘背景测试', () {
    test('支持自己与角色气泡独立定制、JSON 往返无损，且舞台底纱与背景遮罩可拉至 0%', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(uiPreferencesProvider.notifier);

      // 1. 角色气泡改奶油半透，我的气泡改 0% 纯透浮字，互不干扰
      const customAi = ChatBubbleSideStyle(
        colorValue: 0xFFFFFBF7,
        opacity: 0.86,
        radius: 22,
        tailStyle: BubbleTailStyle.dialogue,
        borderMode: BubbleBorderMode.luminous,
        shadowMode: BubbleShadowMode.soft,
        enableGloss: true,
      );
      const customUser = ChatBubbleSideStyle(
        colorValue: 0xFFFB7299,
        gradientEndColorValue: 0xFFF472B6,
        opacity: 0.0,
        radius: 14,
        tailStyle: BubbleTailStyle.editorial,
        borderMode: BubbleBorderMode.none,
        shadowMode: BubbleShadowMode.none,
        enableGloss: false,
      );
      ctrl.setAiBubbleStyle(customAi);
      ctrl.setUserBubbleStyle(customUser);

      final prefs = container.read(uiPreferencesProvider);
      expect(prefs.bubbleStyle.presetId, 'custom');
      expect(prefs.bubbleStyle.aiBubble, customAi);
      expect(prefs.bubbleStyle.userBubble, customUser);

      // JSON 往返无损
      final roundTrip =
          ChatBubbleCustomization.fromJson(prefs.bubbleStyle.toJson());
      expect(roundTrip, prefs.bubbleStyle);

      // 2. 背景遮罩、舞台底纱与毛玻璃模糊均可降到 0.0
      ctrl.applyPureTransparentStageMode();
      ctrl.setGlassBlur(0.0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final purePrefs = container.read(uiPreferencesProvider);
      expect(purePrefs.backdropDim, 0.0);
      expect(purePrefs.chatStageOpacity, 0.0);
      expect(purePrefs.glassBlur, 0.0);

      final sp = await SharedPreferences.getInstance();
      expect(sp.getDouble('moyu_ui_backdrop_dim'), 0.0);
      expect(sp.getDouble('moyu_ui_chat_stage_opacity'), 0.0);
    });

    test('智能文字高对比护航：深色主题选奶白气泡自动切深炭字，0%纯透气泡自动启护眼微阴影', () {
      final darkTokens = buildTavernTheme(
        TavernThemePreset.starlightOracle,
      ).extension<TavernThemeTokens>()!;
      final lightTokens = buildTavernTheme(
        TavernThemePreset.bilibiliSakura,
      ).extension<TavernThemeTokens>()!;

      // 暗色主题下选奶油纯白气泡 -> 深炭文字（杜绝白底白字）
      final creamOnDark = TavernStyledBubbleContainer.resolveTextLook(
        style: ChatBubbleStylePreset.creamCompanion.aiBubble,
        isUser: false,
        accentColor: const Color(0xFFFB7299),
        tokens: darkTokens,
      );
      expect(creamOnDark.isLightBubble, isTrue);
      expect(creamOnDark.textColorOverride, isNotNull);
      expect(creamOnDark.textColorOverride!.computeLuminance(), lessThan(0.15));

      // 浅色主题下选曜石深黑气泡 -> 柔白文字
      const darkObsidian = ChatBubbleSideStyle(
        colorValue: 0xFF141826,
        opacity: 0.85,
      );
      final darkOnLight = TavernStyledBubbleContainer.resolveTextLook(
        style: darkObsidian,
        isUser: false,
        accentColor: const Color(0xFFFB7299),
        tokens: lightTokens,
      );
      expect(darkOnLight.isLightBubble, isFalse);
      expect(darkOnLight.textColorOverride, isNotNull);
      expect(
        darkOnLight.textColorOverride!.computeLuminance(),
        greaterThan(0.8),
      );

      // 0% 纯透明浮字气泡 -> 纯白文字 + 双层柔和微阴影护航
      final pureFloatLook = TavernStyledBubbleContainer.resolveTextLook(
        style: ChatBubbleStylePreset.pureFloat.aiBubble,
        isUser: false,
        accentColor: const Color(0xFFFB7299),
        tokens: darkTokens,
      );
      expect(pureFloatLook.isTransparentFloat, isTrue);
      expect(pureFloatLook.textShadows, isNotNull);
      expect(pureFloatLook.textShadows!.length, greaterThanOrEqualTo(2));
    });

    testWidgets(
      '桌面端剧场聊天室开启 0% 纯透明舞台后，中枢玻璃层完全透明且零模糊（直看完整清晰立绘）',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final firstChar = container.read(characterListProvider).first;

        // 开启 0% 纯透明舞台 + 奶油半透气泡
        final prefsCtrl = container.read(uiPreferencesProvider.notifier);
        prefsCtrl.applyBubblePreset(ChatBubbleStylePreset.creamCompanion);
        prefsCtrl.applyPureTransparentStageMode();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: ChatScreen(characterId: firstChar.id),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final stageGlass = tester.widget<GlassSurface>(
          find.byKey(const Key('desktop_chat_stage_surface')),
        );
        expect(stageGlass.enableBlur, isFalse);
        expect(stageGlass.blur, 0.0);
        expect(stageGlass.color, Colors.transparent);
      },
    );

    testWidgets(
      '设置页可打开气泡与纯透背景工坊，切换预设、分别修改角色/我的气泡并一键0%透明（手机与平板均零溢出）',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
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
              home: const AppSettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final openBtn = find.byKey(const Key('open_bubble_style_studio_btn'));
        await tester.scrollUntilVisible(
          openBtn,
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(openBtn, findsOneWidget);

        await tester.tap(openBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('bubble_style_studio_modal')),
          findsOneWidget,
        );

        // 点击「奶油半透」预设
        await tester.tap(find.byKey(const Key('bubble_preset_cream_companion')));
        await tester.pumpAndSettle();
        expect(
          container.read(uiPreferencesProvider).bubbleStyle.presetId,
          'cream_companion',
        );

        // 点击「一键 0% 透明赏立绘」
        await tester.tap(
          find.byKey(const Key('bubble_studio_pure_transparent_btn')),
        );
        await tester.pumpAndSettle();
        expect(container.read(uiPreferencesProvider).chatStageOpacity, 0.0);
        expect(container.read(uiPreferencesProvider).backdropDim, 0.0);

        // 切到「我的气泡样式」页签并独立改配色为「樱绯渐层」
        final userTab = find.byKey(const Key('bubble_tab_user'));
        await tester.ensureVisible(userTab);
        await tester.tap(userTab);
        await tester.pumpAndSettle();

        final sakuraSwatch = find.text('樱绯渐层');
        await tester.ensureVisible(sakuraSwatch);
        await tester.tap(sakuraSwatch);
        await tester.pumpAndSettle();

        final updated = container.read(uiPreferencesProvider).bubbleStyle;
        expect(updated.userBubble.colorValue, 0xFFFB7299);
        // 角色气泡仍保留奶油纯白，彼此独立
        expect(updated.aiBubble.colorValue, 0xFFFFFBF7);

        // 切至平板竖屏 820x1180 验证居中弹窗零溢出
        tester.view.physicalSize = const Size(820, 1180);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
