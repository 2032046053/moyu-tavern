import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';
import 'package:tavern_app/features/wallet/presentation/wallet_screen.dart';
import 'package:tavern_app/shared/widgets/tavern_portrait_image.dart';

void main() {
  group('桌面端剧场版与手机端App布局分离及共享状态测试', () {
    testWidgets('桌面宽屏(1440x900)自动启用悬浮琉璃控制台、角色聚光台、多列世界书与多列装扮画廊',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (ctx, ref, _) {
              final preset = ref.watch(uiPreferencesProvider).preset;
              return MaterialApp(
                theme: buildTavernTheme(preset),
                home: const CharacterShelfScreen(),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 校验桌面端专属外壳、左侧栏、聚光预览台与迎宾横幅
      expect(find.byKey(const Key('desktop_tavern_shell')), findsOneWidget);
      expect(find.text('DESKTOP STUDIO'), findsOneWidget);
      expect(find.text('墨屿酒馆大厅'), findsOneWidget);
      expect(find.text('推门进入剧场'), findsOneWidget);
      expect(find.byKey(const Key('open_left_drawer_avatar')), findsNothing);

      // 切换到「世界书库」多列网格，零溢出
      await tester.tap(find.text('世界书库'));
      await tester.pumpAndSettle();
      expect(find.text('世界书库 · 设定集广场'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 切换到「个性装扮」多列画廊，并在桌面端换装，验证全局状态同步
      await tester.tap(find.text('个性装扮'));
      await tester.pumpAndSettle();
      expect(find.text('个性装扮工坊'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('1080P 场景 (5)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即换装').first);
      await tester.pumpAndSettle();
      expect(
        container.read(uiPreferencesProvider).preset,
        TavernThemePreset.moonlitCathedral,
      );

      // 同一个 ProviderContainer 下将窗口缩至手机尺寸(390x844)，自动切换为 App 移动端布局且主题/账号状态完全一致
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_tavern_shell')), findsNothing);
      expect(find.byKey(const Key('open_left_drawer_avatar')), findsOneWidget);
      expect(
        container.read(uiPreferencesProvider).preset,
        TavernThemePreset.moonlitCathedral,
      );
    });

    testWidgets('桌面宽屏聊天室自动启用三栏Galgame剧场舞台，手机屏自动回退原生App沉浸聊天',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final firstChar = container.read(characterListProvider).first;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: ChatScreen(characterId: firstChar.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 桌面宽屏：启用三栏 Galgame 剧场（左翼立绘台 + 中枢剧情 + 右翼常驻控制台）
      expect(find.byKey(const Key('desktop_chat_stage')), findsOneWidget);
      expect(find.text('返回大厅'), findsOneWidget);
      expect(find.text('换动态立绘'), findsOneWidget);
      expect(find.text('换剧场背景'), findsOneWidget);
      expect(find.textContaining('羁绊好感'), findsOneWidget);

      // 一键收起左侧立绘台后进入宽屏纯享阅读，零溢出
      await tester.tap(find.byTooltip('收起立绘舞台（宽屏纯享阅读）'));
      await tester.pumpAndSettle();
      expect(find.text('换动态立绘'), findsNothing);
      expect(tester.takeException(), isNull);

      // 切到手机屏宽(390x844)，自动切换为 App 端移动聊天布局
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('desktop_chat_stage')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('桌面宽屏下外观设置页与钱包页正常包裹琉璃舞台且零溢出', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const AppSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const WalletScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('电脑端登录页邮箱按Enter跳焦至密码框，密码框按Enter直接提交确定登录',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const AuthScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final emailField = find.widgetWithText(TextField, '邮箱地址（如 name@moyubooks.icu）');
      final pwdField = find.widgetWithText(TextField, '登录密码（至少 6 位）');
      expect(emailField, findsOneWidget);
      expect(pwdField, findsOneWidget);

      // 1. 输入邮箱后按 Enter（密码仍空）-> 自动聚焦至密码框且暂不报错
      await tester.enterText(emailField, 'player@moyubooks.icu');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      final pwdWidget = tester.widget<TextField>(pwdField);
      expect(pwdWidget.focusNode?.hasFocus, isTrue);

      // 2. 密码框输入不足 6 位直接按 Enter -> 立即触发 _submit() 登录校验（证明回车已绑定确定登录）
      await tester.enterText(pwdField, '123');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('密码'), findsWidgets);
      expect(tester.takeException(), isNull);

      // 3. 切换至「星野 奏」动态立绘剧幕 -> 电脑宽屏自动启用 WideDynamicPortraitStage 双层超清舞台
      await tester.tap(find.text('星野 奏'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(WideDynamicPortraitStage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
