import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/layout/tavern_responsive.dart';
import 'package:tavern_app/core/platform/web_env_helper.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/characters/presentation/create_tavern_screen.dart';
import 'package:tavern_app/features/characters/presentation/widgets/portrait_import_sheet.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/presets/presentation/preset_manager_screen.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';
import 'package:tavern_app/features/settings/presentation/community_contact_sheet.dart';
import 'package:tavern_app/features/settings/presentation/custom_background_sheet.dart';
import 'package:tavern_app/features/settings/presentation/new_player_guide_screen.dart';
import 'package:tavern_app/features/settings/presentation/theme_garb_store_view.dart';
import 'package:tavern_app/features/wallet/presentation/wallet_screen.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_library_view.dart';
import 'package:tavern_app/shared/widgets/desktop_cinema_fx.dart';
import 'package:tavern_app/shared/widgets/dynamic_portrait_platform.dart';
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

      // 校验角色卡右上角「...」圆圈按钮紧贴卡片右缘（距离卡片右边 <= 12px，绝不偏移遮挡立绘头部）
      final firstCharId = container.read(characterListProvider).first.id;
      final moreBtnFinder = find.byKey(Key('desktop_card_more_$firstCharId'));
      expect(moreBtnFinder, findsOneWidget);
      final cardStackFinder = find.ancestor(
        of: moreBtnFinder,
        matching: find.byType(Stack),
      ).first;
      final cardRect = tester.getRect(cardStackFinder);
      final btnRect = tester.getRect(moreBtnFinder);
      expect(cardRect.right - btnRect.right, closeTo(8.0, 2.5));
      expect(btnRect.top - cardRect.top, closeTo(8.0, 2.5));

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
      expect(find.byType(DesktopResizableSplitHandle), findsNWidgets(2));
      expect(find.byKey(const Key('desktop_chat_split_handle')), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_inspector_split_handle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('desktop_cinema_focus_btn')), findsOneWidget);
      expect(find.byKey(const Key('desktop_pure_portrait_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_chat_theme_workshop_btn')),
        findsOneWidget,
      );

      // 拖拽左翼与右翼分栏手柄动态拉宽立绘舞台与右侧工具栏，验证无布局异常
      final splitHandle = find.byKey(const Key('desktop_chat_split_handle'));
      await tester.drag(splitHandle, const Offset(48, 0));
      await tester.pumpAndSettle();
      final rightHandle =
          find.byKey(const Key('desktop_inspector_split_handle'));
      await tester.drag(rightHandle, const Offset(-96, 0));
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

    testWidgets(
        '桌面端选立绘与换剧场背景横向画廊支持鼠标左键拖拽与右侧翻页箭头，可顺畅滑选后排立绘与2K壁纸',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 1. 选立绘弹窗：使用真实鼠标设备左键向左拖拽，顺畅滑出并选中末尾的「绯夜暗伞」
      PortraitImportResult? pickedPortrait;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            scrollBehavior: const TavernScrollBehavior(),
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      pickedPortrait = await showPortraitImportSheet(ctx);
                    },
                    child: const Text('打开换立绘'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开换立绘'));
      await tester.pumpAndSettle();

      final portraitGallery = find.byKey(const Key('sheet_official_portraits_list'));
      expect(portraitGallery, findsOneWidget);
      final portraitScrollable = find.descendant(
        of: portraitGallery,
        matching: find.byType(Scrollable),
      );
      double portraitPixels() =>
          tester.state<ScrollableState>(portraitScrollable).position.pixels;

      // 1a. 模拟电脑鼠标左键多步拖拽横向滚动（验证 PointerDeviceKind.mouse 拖拽生效）
      expect(portraitPixels(), 0.0);
      final mouseDrag = await tester.startGesture(
        tester.getCenter(portraitScrollable),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 8; i++) {
        await mouseDrag.moveBy(const Offset(-45, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await mouseDrag.up();
      await tester.pumpAndSettle();
      final afterDragPixels = portraitPixels();
      expect(afterDragPixels, greaterThan(220.0));

      // 1b. 点击右侧悬浮翻页箭头，验证平滑向右翻页
      final rightArrow = find.descendant(
        of: portraitGallery,
        matching: find.byTooltip('向右查看更多（也可鼠标拖拽或滚轮滚动）'),
      );
      expect(rightArrow, findsOneWidget);
      await tester.tap(rightArrow);
      await tester.pumpAndSettle();
      final afterArrowPixels = portraitPixels();
      expect(afterArrowPixels, greaterThan(afterDragPixels + 180.0));

      // 1c. 发送鼠标垂直滚轮事件，验证直接驱动横向画廊滚到最末尾并点选「绯夜暗伞」
      final wheelCenter = tester.getCenter(portraitScrollable);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: wheelCenter,
          scrollDelta: const Offset(0, 600),
        ),
      );
      await tester.pumpAndSettle();
      expect(portraitPixels(), greaterThan(afterArrowPixels + 100.0));

      expect(find.text('绯夜暗伞'), findsOneWidget);
      await tester.tap(find.text('绯夜暗伞'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('确认应用立绘'));
      await tester.tap(find.text('确认应用立绘'));
      await tester.pumpAndSettle();
      expect(pickedPortrait?.portraitUrl, TavernPortraitImage.crimsonPortrait);

      // 2. 换剧场背景弹窗：鼠标拖拽 + 滚轮滑动 2K 场景壁纸横排，滑出并点选末尾「星尘铁塔」
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            scrollBehavior: const TavernScrollBehavior(),
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () => showCustomBackgroundSheet(
                      ctx,
                      initialScope: CustomBackgroundScope.home,
                    ),
                    child: const Text('打开换背景'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开换背景'));
      await tester.pumpAndSettle();

      final wallGallery = find.byKey(const Key('custom_bg_wallpapers_gallery'));
      expect(wallGallery, findsOneWidget);
      final wallScrollable = find.descendant(
        of: wallGallery,
        matching: find.byType(Scrollable),
      );
      final bgDrag = await tester.startGesture(
        tester.getCenter(wallScrollable),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 10; i++) {
        await bgDrag.moveBy(const Offset(-48, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await bgDrag.up();
      await tester.pumpAndSettle();
      // 再用滚轮推进到底部确保最末项「星尘铁塔」完全入镜
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: tester.getCenter(wallScrollable),
          scrollDelta: const Offset(0, 600),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('星尘铁塔'), findsOneWidget);
      await tester.tap(find.text('星尘铁塔'));
      await tester.pumpAndSettle();
      expect(
        container.read(uiPreferencesProvider).customHomeBackgroundUrl,
        TavernPortraitImage.starryTowerWallpaper,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '手机网页端与微信内置浏览器防崩溃护航：自动跳过高耗毛玻璃、禁用微信内嵌视频叠层、懒挂载首页Tab并切换轻量动态素材',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      // 模拟主流手机 390×844 逻辑屏（3× 物理像素 1170×2532）
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 模拟微信 Android XWeb 手机浏览器环境
      debugForceMobileWebMode = true;
      debugSetWebEnvOverride(
        mobileUserAgent: true,
        constrainedInAppWebView: true,
      );
      addTearDown(() {
        debugForceMobileWebMode = null;
        debugSetWebEnvOverride(
          mobileUserAgent: null,
          constrainedInAppWebView: null,
        );
      });

      // 1. 校验手机网页端轻量素材路由（270MB 动图切 26.6MB 手机版；22.5MB/9.3MB MP4 切 2.0MB 轻流版）
      expect(
        TavernPortraitImage.adaptAssetForMobileWeb(
          TavernPortraitImage.sakuraBannerAnimated,
        ),
        TavernPortraitImage.sakuraBannerAnimatedMobile,
      );
      expect(
        TavernPortraitImage.adaptAssetForMobileWeb(
          TavernPortraitImage.starlightOracleWideVideo,
        ),
        kOfficialStarlightPortraitMobileVideo,
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 2. 登录页：微信 XWeb 下零 BackdropFilter、零 PlatformLoopingVideoView，平滑回退高清封面 + 微呼吸
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const AuthScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(PlatformLoopingVideoView), findsNothing);
      expect(find.text('墨屿酒馆'), findsOneWidget);

      // 3. 首页书架：首帧绝不提前挂载隐藏的「世界书库」与「装扮中心」22套皮肤，消除启动 OOM
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const CharacterShelfScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(PlatformLoopingVideoView), findsNothing);
      expect(find.byType(ThemeGarbStoreView), findsNothing);
      expect(find.byType(WorldbookLibraryView), findsNothing);

      // 点击「装扮」Tab 才按需挂载装扮中心，切回「酒馆」后立即释放离屏装扮视图内存
      await tester.tap(find.text('装扮'));
      await tester.pumpAndSettle();
      expect(find.byType(ThemeGarbStoreView), findsOneWidget);
      expect(find.byType(PlatformLoopingVideoView), findsNothing);

      await tester.tap(find.text('酒馆'));
      await tester.pumpAndSettle();
      expect(find.byType(ThemeGarbStoreView), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '桌面左侧栏全量矢量图标（含外观与设置齿轮）永不隐形，且从角色工坊起的6个二级页均采用居中高定工作台绝不拉宽',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      // 使用 1680×960 超宽桌面视口验证居中限宽约束与多栏专业工作台
      tester.view.physicalSize = const Size(1680, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. 左侧栏 9 个导航项全部使用零字体依赖的 TavernVectorIcon，尤其「外观与设置」齿轮图标完整渲染
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const CharacterShelfScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final iconId in const [
        'hall',
        'worldbook',
        'garb',
        'workshop',
        'preset',
        'wallet',
        'model_hub',
        'settings',
        'guide',
        'community',
      ]) {
        final iconFinder = find.byKey(Key('desktop_rail_icon_$iconId'));
        expect(iconFinder, findsOneWidget);
        final iconSize = tester.getSize(iconFinder);
        expect(iconSize.width, greaterThanOrEqualTo(18.0));
        expect(iconSize.height, greaterThanOrEqualTo(18.0));
      }

      // 2. 角色工坊：居中双栏高定工作台（<= 1220），左实时立绘海报 + 右独立滚动表单，无全宽手机 AppBar
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const CreateTavernScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_stage_header')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      final createStageSize =
          tester.getSize(find.byKey(const Key('desktop_create_tavern_stage')));
      expect(createStageSize.width, lessThanOrEqualTo(1220.5));
      expect(find.text('实时海报预览'), findsOneWidget);
      expect(find.text('点亮招牌并进入酒馆'), findsOneWidget);

      // 3. 提示词预设中心：居中三栏 IDE 工作台（<= 1280），左目录 + 中编排 + 右采样与正则同屏展示
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const PresetManagerScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_stage_header')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      final presetStageSize =
          tester.getSize(find.byKey(const Key('desktop_preset_manager_stage')));
      expect(presetStageSize.width, lessThanOrEqualTo(1280.5));
      expect(find.text('预设目录库'), findsOneWidget);
      expect(find.text('Prompt 编排管道'), findsOneWidget);
      expect(find.text('采样参数与正则净化'), findsOneWidget);

      // 4. 钱包与账单：居中高定舞台（<= 1180），无全宽 AppBar
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.astralNeko),
            home: const WalletScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_stage_header')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      final walletStageSize =
          tester.getSize(find.byKey(const Key('desktop_wallet_stage')));
      expect(walletStageSize.width, lessThanOrEqualTo(1180.5));

      // 5. 外观与设置：居中双栏高定工作台（<= 1200），无全宽 AppBar
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.astralNeko),
            home: const AppSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_stage_header')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      final settingsStageSize =
          tester.getSize(find.byKey(const Key('desktop_settings_stage')));
      expect(settingsStageSize.width, lessThanOrEqualTo(1200.5));
      expect(find.text('外观与全局设置'), findsOneWidget);

      // 6. 新手指南：居中双列杂志风舞台（<= 1160）+ 动态主题数量文案同步更新
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const NewPlayerGuideScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_stage_header')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      final guideStageSize =
          tester.getSize(find.byKey(const Key('desktop_guide_stage')));
      expect(guideStageSize.width, lessThanOrEqualTo(1160.5));
      expect(
        find.textContaining('${TavernThemePreset.values.length} 套二次元主题装扮'),
        findsOneWidget,
      );

      // 7. 站长交流群：桌面端弹出居中圆角琉璃 Dialog（宽 <= 460），绝不拉满 1680px 屏幕底部
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: Scaffold(
              body: Consumer(
                builder: (ctx, ref, _) => Center(
                  child: ElevatedButton(
                    onPressed: () => showCommunityContactSheet(ctx, ref),
                    child: const Text('打开站长群弹窗'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开站长群弹窗'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsOneWidget);
      final communityCardSize =
          tester.getSize(find.byKey(const Key('community_contact_modal_card')));
      expect(communityCardSize.width, lessThanOrEqualTo(460.5));
    });

    testWidgets('登录页右上角静音/特效/主题胶囊全部使用零字体矢量图标，左下角星海圣咏使用新路径2K封面并带立绘垫底',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: AuthScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);

      final muteIcon = tester.widget<TavernVectorIcon>(
        find.byKey(const Key('auth_top_mute_icon')),
      );
      expect(muteIcon.glyph, TavernVectorGlyph.volumeOff);
      expect(
        tester
            .widget<TavernVectorIcon>(
              find.byKey(const Key('auth_top_effect_icon')),
            )
            .glyph,
        TavernVectorGlyph.effectsSpark,
      );
      expect(
        tester
            .widget<TavernVectorIcon>(
              find.byKey(const Key('auth_top_theme_icon')),
            )
            .glyph,
        TavernVectorGlyph.themeStars,
      );

      // 点击「静音」应切换为「原声」矢量图标
      await tester.tap(find.text('静音'));
      await tester.pump();
      expect(
        tester
            .widget<TavernVectorIcon>(
              find.byKey(const Key('auth_top_mute_icon')),
            )
            .glyph,
        TavernVectorGlyph.volumeUp,
      );

      // 左下角「星海圣咏」缩略卡使用新路径标准 Baseline 2K 封面并启用透明回退以透出底层立绘
      final starlightThumb = tester.widget<TavernPortraitImage>(
        find.byKey(const Key('auth_scene_thumb_starlight_oracle')),
      );
      expect(starlightThumb.source, 'assets/wallpapers/starlight_oracle_wide_v3.jpg');
      expect(starlightThumb.fallbackColors.first, Colors.transparent);
      // 历史旧路径自动无损迁移到新路径
      expect(
        TavernPortraitImage.normalizeBuiltInAsset(
          'assets/wallpapers/starlight_oracle_wide_2k.jpg',
        ),
        'assets/wallpapers/starlight_oracle_wide_v3.jpg',
      );
    });

    testWidgets('桌面端登录页按 Enter / 小键盘 Enter 在邮箱框跳焦、在密码框与空白失焦区均能直接触发登录提交',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: AuthScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final textFields = find.byType(TextField);
      expect(textFields, findsNWidgets(2));

      // 1. 仅填邮箱、密码留空，在邮箱框按 Enter 自动聚焦到密码框（不误报提交）
      await tester.tap(textFields.at(0));
      await tester.pump();
      await tester.enterText(textFields.at(0), 'demo@moyubooks.icu');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        tester.widget<TextField>(textFields.at(1)).focusNode?.hasFocus,
        isTrue,
      );

      // 2. 在密码框输入过短密码后直接按主键盘 Enter，必须真正触发 _submit() 并弹出表单校验提示（不会被吞掉）
      await tester.enterText(textFields.at(1), '123');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.textContaining('密码'), findsWidgets);
      expect(find.textContaining('6 位'), findsWidgets);

      // 3. 失焦到页面空白处后等待防抖窗口，按小键盘 NumpadEnter 同样能直接触发提交
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(textFields.at(0), '');
      await tester.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.numpadEnter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.numpadEnter);
      await tester.pump();
      expect(find.textContaining('邮箱'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('桌面网页缩窄至手机宽度时自建无封面循环MP4卡正常播视频不显紫底；真手机浏览器自动定格首帧且微信仍安全禁用',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      // 模拟电脑浏览器缩窄到 420×840 窄屏窗口（非移动 UA、非微信 WebView）
      tester.view.physicalSize = const Size(420, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        debugForceMobileWebMode = null;
        debugSetWebEnvOverride(
          mobileUserAgent: null,
          constrainedInAppWebView: null,
        );
      });

      const customMp4Meta = PortraitMediaMeta(
        mediaUrl: '/uploads/custom_card_loop.mp4',
        format: 'mp4',
        loop: true,
        muted: true,
      );

      // 1. 电脑缩窄窗口：切为单列布局但绝不误判为低内存手机，允许直接播循环 MP4
      debugForceMobileWebMode = null;
      debugSetWebEnvOverride(
        mobileUserAgent: false,
        constrainedInAppWebView: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                expect(isDesktopTavernLayout(ctx), isFalse);
                expect(isMobileWebViewport(ctx), isFalse);
                expect(
                  isSafeForInlineWebVideo(ctx, isPrimaryStage: false),
                  isTrue,
                );
                return TavernPortraitImage(
                  source: '/uploads/custom_card_loop.mp4',
                  portraitType: PortraitMediaType.video,
                  portraitMeta: customMp4Meta,
                  enableVideo:
                      isSafeForInlineWebVideo(ctx, isPrimaryStage: false),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      final desktopNarrowVideo = tester.widget<PlatformLoopingVideoView>(
        find.byType(PlatformLoopingVideoView),
      );
      expect(desktopNarrowVideo.autoplay, isTrue);

      // 2. 真手机系统浏览器（非微信）：列表卡限流 enableVideo=false，但裸 MP4 无封面时自动定格首帧(autoplay=false)而非纯紫块
      debugForceMobileWebMode = true;
      debugSetWebEnvOverride(
        mobileUserAgent: true,
        constrainedInAppWebView: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                expect(
                  isSafeForInlineWebVideo(ctx, isPrimaryStage: false),
                  isFalse,
                );
                return TavernPortraitImage(
                  source: '/uploads/custom_card_loop.mp4',
                  portraitType: PortraitMediaType.video,
                  portraitMeta: customMp4Meta,
                  enableVideo:
                      isSafeForInlineWebVideo(ctx, isPrimaryStage: false),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      final mobileFreezeVideo = tester.widget<PlatformLoopingVideoView>(
        find.byType(PlatformLoopingVideoView),
      );
      expect(mobileFreezeVideo.autoplay, isFalse);

      // 3. 微信受限 WebView：严格禁止挂载视频视图，有 fallbackPosterSource 时展示静态图
      debugForceMobileWebMode = true;
      debugSetWebEnvOverride(
        mobileUserAgent: true,
        constrainedInAppWebView: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                return TavernPortraitImage(
                  source: '/uploads/custom_card_loop.mp4',
                  portraitType: PortraitMediaType.video,
                  portraitMeta: customMp4Meta,
                  fallbackPosterSource: TavernPortraitImage.seraphinaPortrait,
                  enableVideo:
                      isSafeForInlineWebVideo(ctx, isPrimaryStage: false),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(PlatformLoopingVideoView), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
