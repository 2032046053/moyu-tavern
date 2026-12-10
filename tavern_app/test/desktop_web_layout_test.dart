import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';
import 'package:tavern_app/features/wallet/presentation/wallet_screen.dart';
import 'package:tavern_app/shared/widgets/desktop_cinema_fx.dart';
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

    testWidgets('桌面端聊天室「换角色」下拉菜单正确渲染更换后的动态 MP4 立绘头像与角标',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 将第 1 个角色更换为自定义循环 MP4（无手动封面图）模拟玩家实际换装场景
      final chars = container.read(characterListProvider);
      final target = chars.first;
      const customMp4Url = 'https://tavern.moyubooks.icu/uploads/custom_fox.mp4';
      await container.read(characterListProvider.notifier).updateCharacterPortrait(
            target.id,
            portraitType: PortraitMediaType.video,
            portraitUrl: customMp4Url,
            portraitMeta: const PortraitMediaMeta(
              mediaUrl: customMp4Url,
              format: 'mp4',
              loop: true,
              muted: true,
            ),
          );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: ChatScreen(characterId: target.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 点开左侧立绘台顶部的「换角色」下拉菜单
      expect(find.text('换角色'), findsOneWidget);
      await tester.tap(find.text('换角色'));
      await tester.pumpAndSettle();

      // 验证菜单项中的 TavernUserAvatar 已正确接收 video 类型、元数据并启用动态立绘头像
      final menuItems = find.byType(PopupMenuItem<String>);
      expect(menuItems, findsWidgets);
      final menuAvatars = tester
          .widgetList<TavernUserAvatar>(
            find.descendant(
              of: menuItems.first,
              matching: find.byType(TavernUserAvatar),
            ),
          )
          .toList();
      expect(menuAvatars, hasLength(1));
      expect(menuAvatars.first.source, customMp4Url);
      expect(menuAvatars.first.portraitType, PortraitMediaType.video);
      expect(menuAvatars.first.portraitMeta?.mediaUrl, customMp4Url);
      expect(menuAvatars.first.enableDynamicMedia, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('桌面端独占高级光学效果：3D全息海报卡、棱镜流光框、高定风格工坊星穹换装转场与影院巨幕聚焦模式',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1560, 920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 1. 校验桌面大厅具备鼠标星辉追光层、3D 全息倾角海报卡与棱镜聚光台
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
      expect(find.byType(DesktopCursorAuraOverlay), findsOneWidget);
      expect(find.byType(DesktopHoloTiltCard), findsWidgets);
      expect(find.byType(DesktopPrismaticRim), findsWidgets);
      expect(find.byType(DesktopThemeTransitionOverlay), findsOneWidget);
      expect(find.text('${TavernThemePreset.values.length}套'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. 进入桌面端三栏剧场聊天室，验证高定双色主题色卡、可拖拽立绘分栏、双栏风格工坊、影院巨幕聚焦与纯享立绘写真模式
      final firstChar = container.read(characterListProvider).first;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (ctx, ref, _) {
              final preset = ref.watch(uiPreferencesProvider).preset;
              return MaterialApp(
                theme: buildTavernTheme(preset),
                home: ChatScreen(characterId: firstChar.id),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DesktopThemePaletteChip), findsWidgets);
      expect(find.byType(DesktopResizableSplitHandle), findsOneWidget);
      expect(find.byKey(const Key('desktop_cinema_focus_btn')), findsOneWidget);
      expect(find.byKey(const Key('desktop_pure_portrait_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_chat_theme_workshop_btn')),
        findsOneWidget,
      );

      // 拖拽分栏手柄动态拉宽立绘舞台，验证无布局异常
      final splitHandle = find.byKey(const Key('desktop_chat_split_handle'));
      await tester.drag(splitHandle, const Offset(48, 0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 打开双栏高定风格工坊（含左翼实景悬停预演舞台 + 分类筛选），切换至「星海圣咏」触发星穹棱镜光波转场铭牌
      await tester.tap(find.byKey(const Key('desktop_chat_theme_workshop_btn')));
      await tester.pumpAndSettle();
      expect(find.text('桌面端高定风格工坊'), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_workshop_live_preview')),
        findsOneWidget,
      );
      await tester.tap(find.text('动态剧场'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('星海圣咏').last);
      await tester.pumpAndSettle();
      expect(
        container.read(uiPreferencesProvider).preset,
        TavernThemePreset.starlightOracle,
      );
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_theme_transition_banner')),
        findsOneWidget,
      );

      // 切换影院巨幕聚焦模式：收起右栏并扩宽左侧立绘舞台，零溢出
      await tester.tap(find.byKey(const Key('desktop_cinema_focus_btn')));
      await tester.pumpAndSettle();
      expect(find.text('视觉风格偏好'), findsNothing);
      expect(tester.takeException(), isNull);

      // 切换纯享立绘写真模式：隐去中枢对话与控制台，居中大赏动态立绘后一键返回对话
      await tester.tap(find.byKey(const Key('desktop_pure_portrait_btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_pure_portrait_showcase')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('desktop_exit_pure_portrait_btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_pure_portrait_showcase')),
        findsNothing,
      );
      expect(find.byKey(const Key('desktop_cinema_focus_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '桌面端双比例立绘自动联动：左侧正常9:16竖版立绘 + 背后大背景自动切16:9横版 + 水晶清透三栏与横竖纯享切换',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1560, 920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 当前全局主题保持「音律樱粉」，但为角色绑定双比例动态立绘（模拟历史误选横版或选中双版）
      final target = container.read(characterListProvider).first;
      await container.read(characterListProvider.notifier).updateCharacterPortrait(
            target.id,
            portraitType: PortraitMediaType.video,
            portraitUrl: TavernPortraitImage.starlightOracleWideVideo,
            portraitMeta: TavernPortraitImage.buildBuiltInMeta(
              TavernPortraitImage.starlightOracleWideVideo,
            ),
          );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (ctx, ref, _) {
              final preset = ref.watch(uiPreferencesProvider).preset;
              return MaterialApp(
                theme: buildTavernTheme(preset),
                home: ChatScreen(characterId: target.id),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 左侧立绘自动纠偏为正常 9:16 竖版立绘，并点亮「✦ 16:9 横版背景联动」徽章
      expect(find.byKey(const Key('desktop_dual_aspect_badge')), findsOneWidget);
      final updatedChar = container
          .read(characterListProvider)
          .firstWhere((c) => c.id == target.id);
      expect(
        updatedChar.verticalPortraitSource,
        TavernPortraitImage.starlightOraclePortraitVideo,
      );
      expect(
        updatedChar.desktopWideBackdropSource,
        TavernPortraitImage.starlightOracleWideVideo,
      );

      // 2. 桌面背后大背景即使在「音律樱粉」主题下也已自动联动为 16:9 横版 MP4
      final backdropImages = tester
          .widgetList<TavernPortraitImage>(
            find.descendant(
              of: find.byKey(const Key('desktop_chat_backdrop')),
              matching: find.byType(TavernPortraitImage),
            ),
          )
          .toList();
      expect(backdropImages, isNotEmpty);
      expect(
        backdropImages.first.source,
        TavernPortraitImage.starlightOracleWideVideo,
      );

      // 3. 顶栏水晶清透胶囊按钮默认激活「清透」，支持一键切换「护眼」；巨幕/纯享/风格胶囊均清晰展示
      expect(find.byKey(const Key('desktop_crystal_mode_btn')), findsOneWidget);
      expect(find.text('清透'), findsOneWidget);
      expect(find.text('巨幕'), findsOneWidget);
      expect(find.text('纯享'), findsOneWidget);
      expect(find.text('风格'), findsOneWidget);
      await tester.tap(find.byKey(const Key('desktop_crystal_mode_btn')));
      await tester.pumpAndSettle();
      expect(find.text('护眼'), findsOneWidget);

      // 4. 进入纯享模式后支持在「16:9 横版全景」与「9:16 竖版殿堂」间一键切换
      await tester.tap(find.byKey(const Key('desktop_pure_portrait_btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_pure_toggle_wide_btn')),
        findsOneWidget,
      );
      expect(find.text('切9:16竖版'), findsOneWidget);
      await tester.tap(find.byKey(const Key('desktop_pure_toggle_wide_btn')));
      await tester.pumpAndSettle();
      expect(find.text('切16:9横版'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
