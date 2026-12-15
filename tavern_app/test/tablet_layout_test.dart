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
import 'package:tavern_app/features/chat/domain/chat_studio_models.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/chat/presentation/widgets/context_compiler_and_state_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/worldline_and_group_sheets.dart';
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

    test('TavernAdaptiveMetrics 核心算法：气泡按列宽、大平板书架自动升 3 列、弹窗扣减软键盘安全不超界', () {
      // 1. 聊天气泡按实际聊天列宽计算
      expect(
        TavernAdaptiveMetrics.chatBubbleMaxWidth(560, compact: true),
        lessThanOrEqualTo(472),
      );
      expect(
        TavernAdaptiveMetrics.chatBubbleMaxWidth(740),
        lessThanOrEqualTo(592),
      );
      expect(TavernAdaptiveMetrics.chatBubbleMaxWidth(1400), 660.0);
      expect(TavernAdaptiveMetrics.chatBubbleMaxWidth(0), 0.0);

      // 2. 平板书架列数与卡片高度平滑计算
      expect(TavernAdaptiveMetrics.shelfGridColumns(640), 2);
      expect(TavernAdaptiveMetrics.shelfGridColumns(772), 2);
      expect(TavernAdaptiveMetrics.shelfGridColumns(852), 3);
      final h2 = TavernAdaptiveMetrics.shelfCardHeight(772, columns: 2);
      final h3 = TavernAdaptiveMetrics.shelfCardHeight(852, columns: 3);
      expect(h2, inInclusiveRange(256.0, 312.0));
      expect(h3, inInclusiveRange(256.0, 312.0));

      // 3. 600px 分屏 & 1024x680 弹起 320px 软键盘时的弹窗最大宽高安全限制
      const splitMetrics = TavernAdaptiveMetrics(
        viewportSize: Size(600, 800),
        viewInsets: EdgeInsets.zero,
        viewPadding: EdgeInsets.zero,
        isTouchPrimary: true,
        platform: TargetPlatform.iOS,
      );
      final splitBox = splitMetrics.modalConstraints(
        preferredMaxWidth: 640,
        preferredMaxHeight: 850,
      );
      expect(splitBox.maxWidth, lessThan(600));
      expect(splitBox.maxHeight, lessThan(800));

      const shortKeyboardMetrics = TavernAdaptiveMetrics(
        viewportSize: Size(1024, 680),
        viewInsets: EdgeInsets.only(bottom: 320),
        viewPadding: EdgeInsets.zero,
        isTouchPrimary: true,
        platform: TargetPlatform.android,
      );
      expect(shortKeyboardMetrics.isKeyboardVisible, isTrue);
      expect(shortKeyboardMetrics.shouldCollapseSecondaryChrome, isTrue);
      final kbBox = shortKeyboardMetrics.modalConstraints(
        preferredMaxWidth: 980,
        preferredMaxHeight: 850,
      );
      expect(kbBox.maxHeight, lessThanOrEqualTo(344));
    });

    testWidgets(
      '大平板竖屏(900x1200)书架自动升级 3 列海报画廊且全程零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(900, 1200);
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

        final gridFinder = find.byKey(const Key('tablet_character_grid'));
        expect(gridFinder, findsOneWidget);
        final sliverGrid = tester.widget<SliverGrid>(gridFinder);
        final delegate =
            sliverGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        expect(delegate.crossAxisCount, 3);
      },
    );

    testWidgets(
      '触控平板横屏(1024x768)不误显键鼠 Enter 提示且输入栏/顶栏热区放大至触控标准',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        debugForceTouchPrimary = true;
        debugForceTargetPlatform = TargetPlatform.iOS;
        addTearDown(() {
          debugForceTouchPrimary = null;
          debugForceTargetPlatform = null;
        });

        tester.view.physicalSize = const Size(1024, 768);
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

        // 触控平板不显示纯键鼠的 Shift+Enter 提示
        expect(find.textContaining('Shift+Enter'), findsNothing);
        // 输入栏语音与发送按钮均为 44x44 触控热区
        final voiceBtnSize =
            tester.getSize(find.byKey(const Key('toggle_voice_input_mode')));
        final sendBtnSize =
            tester.getSize(find.byKey(const Key('chat_send_or_stop_btn')));
        expect(voiceBtnSize.width, greaterThanOrEqualTo(44.0));
        expect(voiceBtnSize.height, greaterThanOrEqualTo(44.0));
        expect(sendBtnSize.width, greaterThanOrEqualTo(44.0));
        expect(sendBtnSize.height, greaterThanOrEqualTo(44.0));

        // 顶栏控制台按钮在触控平板下扩充至 >= 36x36
        final inspectorBtnSize =
            tester.getSize(find.byKey(const Key('desktop_chat_inspector_btn')));
        expect(inspectorBtnSize.width, greaterThanOrEqualTo(36.0));
        expect(inspectorBtnSize.height, greaterThanOrEqualTo(36.0));
      },
    );

    testWidgets(
      '安卓平板矮横屏(1024x680)叠加 320px 软键盘弹出：剧场聊天室与左翼立绘自动紧凑零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        debugForceTouchPrimary = true;
        debugForceTargetPlatform = TargetPlatform.android;
        addTearDown(() {
          debugForceTouchPrimary = null;
          debugForceTargetPlatform = null;
        });

        tester.view.physicalSize = const Size(1024, 680);
        tester.view.devicePixelRatio = 1.0;
        tester.view.viewInsets = const FakeViewPadding(bottom: 320.0);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final firstChar = container.read(characterListProvider).first;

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
        expect(find.byKey(const Key('desktop_chat_stage')), findsOneWidget);
        expect(find.byKey(const Key('chat_send_or_stop_btn')), findsOneWidget);
      },
    );

    testWidgets(
      '四合一剧情工坊弹窗全尺寸平板压力矩阵（600x800分屏 / 1024x680矮横屏 / 叠加320px软键盘）均零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        debugForceTouchPrimary = true;
        addTearDown(() => debugForceTouchPrimary = null);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final chars = container.read(characterListProvider);
        final primaryChar = chars.first;

        final matrix = <({String label, Size size, double kbBottom})>[
          (label: '600x800 平板分屏', size: const Size(600, 800), kbBottom: 0),
          (label: '1024x680 矮横屏', size: const Size(1024, 680), kbBottom: 0),
          (
            label: '1024x680 + 320px 软键盘',
            size: const Size(1024, 680),
            kbBottom: 320,
          ),
        ];

        for (final scenario in matrix) {
          tester.view.physicalSize = scenario.size;
          tester.view.viewInsets = FakeViewPadding(bottom: scenario.kbBottom);

          await tester.pumpWidget(
            MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const Scaffold(body: SizedBox.expand()),
            ),
          );
          await tester.pumpAndSettle();
          final ctx = tester.element(find.byType(Scaffold));

          // 1. 上下文编译器工作台
          showContextCompilerDialog(
            context: ctx,
            characterName: primaryChar.name,
            accentColor: primaryChar.accentColor,
            onCompile: ({simulateLimitTokens, previewConfig}) async =>
                CompiledPromptAst(
              targetLimitTokens: simulateLimitTokens ?? 131072,
              usedTokens: 1200,
              excludedTokens: 0,
              droppedTokens: 0,
              utilization: 0.01,
              categoryBreakdown: const {'character': 600, 'history': 600},
              blocks: const [
                CompiledPromptBlock(
                  blockId: 'char',
                  sourceType: 'character',
                  title: '核心人设',
                  role: 'system',
                  tokenCount: 600,
                  priority: 100,
                  locked: true,
                  excluded: false,
                  truncated: false,
                  canExclude: false,
                  preview: '测试预览',
                ),
              ],
              config: previewConfig ?? const ContextCompilerConfig(),
            ),
            onSaveConfig: (cfg) async => CompiledPromptAst(
              targetLimitTokens: 131072,
              usedTokens: 1200,
              excludedTokens: 0,
              droppedTokens: 0,
              utilization: 0.01,
              categoryBreakdown: const {'character': 600},
              blocks: const [],
              config: cfg,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '上下文编译器在 ${scenario.label} 发生溢出',
          );
          Navigator.of(ctx).pop();
          await tester.pumpAndSettle();

          // 2. 剧情状态与关系变量档案
          showStoryStateStudioDialog(
            context: ctx,
            characterName: primaryChar.name,
            accentColor: primaryChar.accentColor,
            onFetchState: () async => const StoryStateModel(
              version: 2,
              affinity: 72,
              trust: 66,
              location: '星海观景台',
              inventory: ['银怀表'],
              activeQuests: ['守望钟声'],
            ),
            onUpdateState: (_) async => const StoryStateModel(version: 3),
            onRollbackVersion: (_) async => const StoryStateModel(version: 1),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '剧情状态档案在 ${scenario.label} 发生溢出',
          );
          Navigator.of(ctx).pop();
          await tester.pumpAndSettle();

          // 3. 世界线分支树 + 切换至 Diff 对比页
          showWorldlineTreeDialog(
            context: ctx,
            characterName: primaryChar.name,
            accentColor: primaryChar.accentColor,
            onFetchTree: () async => const [
              WorldlineNodeModel(
                id: 'root',
                name: '星夜主线',
                tag: '主线',
                summary: '主线剧情',
                messageCount: 8,
                isActive: true,
              ),
              WorldlineNodeModel(
                id: 'branch_1',
                name: '雾都隐秘分叉线',
                tag: '悬疑',
                summary: '分支剧情',
                parentWorldlineId: 'root',
                forkFromSeq: 3,
                messageCount: 5,
                depth: 1,
              ),
            ],
            onCreateFork: ({
              required String name,
              required String tag,
              required String summary,
              String? forkFromMessageId,
              bool switchImmediately = true,
            }) async =>
                const [],
            onSwitchWorldline: (_) async {},
            onDiffWorldlines: (l, r) async => const WorldlineDiffResult(
              leftName: '星夜主线',
              rightName: '雾都隐秘分叉线',
              forkSeq: 3,
              commonPrefixCount: 2,
              divergenceCount: 1,
              rows: [
                WorldlineDiffRow(
                  seq: 3,
                  status: 'changed',
                  leftRole: 'assistant',
                  leftContent: '主线内容',
                  rightRole: 'assistant',
                  rightContent: '分支内容',
                ),
              ],
            ),
            onMergeNodeToActive: (_, __) async {},
            onDeleteWorldline: (_) async => const [],
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '世界线树在 ${scenario.label} 发生溢出',
          );
          await tester.tap(find.text('双线并排对比 (Diff)'));
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '世界线 Diff 栏在 ${scenario.label} 发生溢出',
          );
          Navigator.of(ctx).pop();
          await tester.pumpAndSettle();

          // 4. 多角色群聊剧场弹窗（600px 分屏严格 <= 600px，告别硬编码 620px 溢出）
          showGroupTheaterDialog(
            context: ctx,
            primaryCharacter: primaryChar,
            allCharacters: chars.take(3).toList(),
            currentConfig: const GroupTheaterConfig(),
            accentColor: primaryChar.accentColor,
            onSaveConfig: ({
              required bool enabled,
              required List<String> memberCharacterIds,
              required GroupTurnPolicy turnPolicy,
              required List<String> mutedCharacterIds,
            }) async =>
                const GroupTheaterConfig(),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '多角色群聊弹窗在 ${scenario.label} 发生溢出',
          );
          final groupDialogSize = tester.getSize(find.byType(Dialog));
          expect(
            groupDialogSize.width,
            lessThanOrEqualTo(scenario.size.width),
            reason: '群聊弹窗宽度不应超过视口宽度',
          );
          Navigator.of(ctx).pop();
          await tester.pumpAndSettle();
        }
      },
    );
  });
}
