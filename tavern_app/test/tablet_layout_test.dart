import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/layout/tavern_responsive.dart';
import 'package:tavern_app/core/platform/web_env_helper.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/characters/presentation/create_tavern_screen.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/presets/presentation/preset_manager_screen.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';
import 'package:tavern_app/features/settings/presentation/model_hub_screen.dart';
import 'package:tavern_app/features/settings/presentation/new_player_guide_screen.dart';
import 'package:tavern_app/features/wallet/presentation/wallet_screen.dart';

void main() {
  group('iPad 与安卓平板全场景自适应布局测试', () {
    test('精准区分 iPad / iPadOS 桌面伪装 / 安卓平板与小屏手机 UA，避免误降平板画质', () {
      const ipadUa =
          'Mozilla/5.0 (iPad; CPU OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';
      const ipadOsDesktopUa =
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15';
      const androidTabletUa =
          'Mozilla/5.0 (Linux; Android 14; Xiaomi Pad 6 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
      const androidPhoneUa =
          'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
      const iphoneUa =
          'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';
      const macDesktopUa = ipadOsDesktopUa;

      expect(detectTabletUserAgent(ipadUa), isTrue);
      expect(detectMobileUserAgent(ipadUa), isFalse);

      expect(detectTabletUserAgent(ipadOsDesktopUa, maxTouchPoints: 5), isTrue);
      expect(
        detectMobileUserAgent(ipadOsDesktopUa, maxTouchPoints: 5),
        isFalse,
      );
      expect(detectTabletUserAgent(macDesktopUa, maxTouchPoints: 0), isFalse);

      expect(detectTabletUserAgent(androidTabletUa), isTrue);
      expect(detectMobileUserAgent(androidTabletUa), isFalse);

      expect(detectTabletUserAgent(androidPhoneUa), isFalse);
      expect(detectMobileUserAgent(androidPhoneUa), isTrue);

      expect(detectTabletUserAgent(iphoneUa), isFalse);
      expect(detectMobileUserAgent(iphoneUa), isTrue);
    });

    testWidgets(
      'iPad Air 竖屏(820x1180)与安卓平板竖屏(768x1200)书架/书库/装扮自动切 2 列画廊且左侧抽屉限宽 <= 400px',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(820, 1180);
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
              home: const CharacterShelfScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 平板竖屏走双列精装海报网格，而非单列拉伸或桌面壳
        expect(find.byKey(const Key('desktop_tavern_shell')), findsNothing);
        expect(find.byKey(const Key('tablet_character_grid')), findsOneWidget);

        // 打开左侧抽屉：宽度受限在 392px 以内，绝不按 86% 糊死整屏
        await tester.tap(find.byKey(const Key('open_left_drawer_avatar')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final drawerSize = tester.getSize(find.byType(Drawer));
        expect(drawerSize.width, lessThanOrEqualTo(400));

        // 关闭抽屉并切换到「世界书库」与「装扮」，均自动使用多列网格且零溢出
        await tester.tapAt(const Offset(760, 500));
        await tester.pumpAndSettle();

        await tester.tap(find.text('世界书库'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('worldbook_multi_grid')), findsOneWidget);

        await tester.tap(find.text('装扮'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('garb_multi_grid')), findsOneWidget);

        // 切到安卓平板竖屏（768x1200）依然零溢出
        tester.view.physicalSize = const Size(768, 1200);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('garb_multi_grid')), findsOneWidget);
      },
    );

    testWidgets(
      'iPad 竖屏(820x1180)聊天室居中限宽 740px、右侧抽屉 <= 400px 且自适应弹窗自动使用居中 Dialog',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(820, 1180);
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

        final centerColFinder = find.byKey(const Key('tablet_chat_center_column'));
        expect(centerColFinder, findsOneWidget);
        expect(tester.getSize(centerColFinder).width, lessThanOrEqualTo(740.5));

        // 打开右侧会话控制抽屉，宽度 <= 400px
        await tester.tap(find.byTooltip('会话与外观控制'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(Drawer)).width, lessThanOrEqualTo(400));

        // 校验 showTavernAdaptiveModal 在平板竖屏走居中 Dialog
        final ctx = tester.element(find.byType(ChatScreen));
        showTavernAdaptiveModal<void>(
          context: ctx,
          builder: (_) => const SizedBox(
            key: Key('tablet_adaptive_modal_body'),
            height: 200,
            child: Center(child: Text('平板居中弹窗')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(
          find.byKey(const Key('tablet_adaptive_modal_body')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'iPad 横屏(1024x768)与安卓平板矮横屏(1024x680)：登录页、大厅壳层与三栏剧场聊天室全程零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 1. 登录页：平板竖屏(820x1180) + iPad横屏(1024x768) + 安卓矮横屏(1024x680)
        for (final sz in const [
          Size(820, 1180),
          Size(1024, 768),
          Size(1024, 680),
        ]) {
          tester.view.physicalSize = sz;
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: const AuthScreen(),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            tester.takeException(),
            isNull,
            reason: 'AuthScreen 在 $sz 出现布局溢出或异常',
          );
          expect(find.byKey(const Key('auth_top_download_btn')), findsOneWidget);
        }

        // 2. 首页大厅壳层(1024x768)：默认自动折叠左翼栏，展开后顶部指挥栏依然零溢出
        tester.view.physicalSize = const Size(1024, 768);
        final container = ProviderContainer();
        addTearDown(container.dispose);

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
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('desktop_tavern_shell')), findsOneWidget);
        expect(find.byTooltip('展开侧栏'), findsOneWidget);

        // 手动展开左翼栏（此时顶栏仅剩 ~750px 净宽），验证紧凑响应式零溢出
        await tester.tap(find.byTooltip('展开侧栏'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byTooltip('折叠侧栏'), findsOneWidget);

        // 3. 横屏平板聊天室(1024x768)：顶栏零溢出，且控制台以侧滑抽屉打开避免压扁中枢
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
        expect(find.byKey(const Key('desktop_chat_stage')), findsOneWidget);

        await tester.tap(find.byKey(const Key('desktop_chat_inspector_btn')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Drawer), findsOneWidget);
      },
    );

    testWidgets(
      '全部核心二级工作台在平板竖屏(820x1180)与横屏(1024x768)双方向均零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pages = <({String name, Widget widget})>[
          (name: '外观与全局设置', widget: const AppSettingsScreen()),
          (name: '模型与语音接口', widget: const ModelHubScreen()),
          (name: '我的钱包', widget: const WalletScreen()),
          (name: '创建专属酒馆', widget: const CreateTavernScreen()),
          (name: '提示词预设中心', widget: const PresetManagerScreen()),
          (name: '新手指南', widget: const NewPlayerGuideScreen()),
        ];

        for (final sz in const [Size(820, 1180), Size(1024, 768)]) {
          tester.view.physicalSize = sz;
          for (final page in pages) {
            await tester.pumpWidget(
              ProviderScope(
                child: MaterialApp(
                  theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                  home: page.widget,
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '${page.name} 在平板分辨率 $sz 出现溢出或异常',
            );
          }
        }
      },
    );
  });
}
