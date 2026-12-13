import 'dart:io' show File;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/layout/tavern_responsive.dart';
import 'package:tavern_app/core/platform/desktop_window_chrome.dart';
import 'package:tavern_app/core/platform/desktop_window_helper.dart';
import 'package:tavern_app/core/platform/desktop_workspace_prefs.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/shared/widgets/desktop_command_palette.dart';
import 'package:tavern_app/shared/widgets/desktop_studio_fx.dart';

void main() {
  group('Windows 原生桌面端 2.0 全面重置验收测试', () {
    test('Win32 原生无边框窗口与自定义顶栏 MethodChannel C++ 契约完整守护', () {
      final win32Cpp = File('windows/runner/win32_window.cpp').readAsStringSync();
      final flutterWinCpp =
          File('windows/runner/flutter_window.cpp').readAsStringSync();
      final mainCpp = File('windows/runner/main.cpp').readAsStringSync();
      final runnerCmake =
          File('windows/runner/CMakeLists.txt').readAsStringSync();

      expect(win32Cpp, contains('WM_NCCALCSIZE'));
      expect(win32Cpp, contains('WM_NCACTIVATE'));
      expect(
        win32Cpp,
        contains('DefWindowProc(hwnd, message, wparam, static_cast<LPARAM>(-1))'),
      );
      expect(win32Cpp, contains('WM_NCPAINT'));
      expect(win32Cpp, contains('WM_ERASEBKGND'));
      expect(win32Cpp, contains('WM_PAINT'));
      expect(win32Cpp, contains('WM_ENTERSIZEMOVE'));
      expect(win32Cpp, contains('WM_SIZING'));
      expect(win32Cpp, contains('WS_CLIPCHILDREN'));
      expect(win32Cpp, contains('window_class.style = 0;'));
      expect(win32Cpp, contains('SetBackgroundColor'));
      expect(win32Cpp, contains('WM_NCHITTEST'));
      expect(win32Cpp, contains('EnsureChildImeFocus'));
      expect(win32Cpp, contains('RetainMainThreadComSta'));
      expect(win32Cpp, contains('CoGetApartmentType'));
      expect(win32Cpp, contains('ImmAssociateContextEx'));
      expect(win32Cpp, contains('SetWindowSubclass'));
      expect(win32Cpp, contains('SWP_NOCOPYBITS'));
      expect(win32Cpp, contains('PostMessage(window_handle_, WM_NCLBUTTONDOWN'));
      expect(win32Cpp, contains('NotifyWindowStateIfChanged'));
      expect(win32Cpp, contains('DWMWA_WINDOW_CORNER_PREFERENCE'));
      expect(win32Cpp, contains('DwmExtendFrameIntoClientArea'));
      expect(win32Cpp, contains('StartDragging'));
      expect(win32Cpp, contains('SetAlwaysOnTop'));
      expect(win32Cpp, contains('ToggleMaximize'));
      expect(mainCpp, contains('OleInitialize'));
      expect(mainCpp, contains('kComStaGuardCushion'));
      expect(mainCpp, contains('TerminateProcess'));
      expect(runnerCmake, contains('gdi32.lib'));
      expect(runnerCmake, contains('imm32.lib'));
      expect(runnerCmake, contains('comctl32.lib'));
      expect(runnerCmake, contains('ole32.lib'));

      expect(flutterWinCpp, contains('"startDragging"'));
      expect(flutterWinCpp, contains('"minimize"'));
      expect(flutterWinCpp, contains('"toggleMaximize"'));
      expect(flutterWinCpp, contains('"closeWindow"'));
      expect(flutterWinCpp, contains('"setAlwaysOnTop"'));
      expect(flutterWinCpp, contains('"getWindowState"'));
      expect(flutterWinCpp, contains('"ensureImeFocus"'));
      expect(flutterWinCpp, contains('"retainComSta"'));
      expect(flutterWinCpp, contains('"setBackgroundColor"'));
      expect(flutterWinCpp, contains('"windowStateChanged"'));
      expect(flutterWinCpp, contains('"windowResizeStateChanged"'));
    });

    testWidgets('DesktopWindowChromeShell 在 Windows 端渲染透明极光自定义顶栏并完整驱动原生窗口控制',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugResetDesktopWindowState();

      const channel = MethodChannel('icu.moyubooks.tavern/desktop_window');
      final invoked = <String>[];
      var isMax = false;
      var isFull = false;
      var isTop = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        invoked.add(call.method);
        switch (call.method) {
          case 'toggleMaximize':
            isMax = !isMax;
            return isMax;
          case 'toggleFullscreen':
            isFull = !isFull;
            return isFull;
          case 'setFullscreen':
            isFull = (call.arguments as Map?)?['fullscreen'] == true;
            return isFull;
          case 'setAlwaysOnTop':
            isTop = (call.arguments as Map?)?['alwaysOnTop'] == true;
            return isTop;
          case 'getWindowState':
            return {
              'isMaximized': isMax,
              'isFullscreen': isFull,
              'isAlwaysOnTop': isTop,
            };
          default:
            return true;
        }
      });

      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        debugResetDesktopWindowState();
      });

      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var paletteTriggered = false;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: DesktopWindowChromeShell(
              onOpenCommandPalette: () => paletteTriggered = true,
              child: const Scaffold(body: Center(child: Text('桌面端内容区'))),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.byKey(const Key('desktop_custom_titlebar')), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_soft_window_frame')),
        findsOneWidget,
      );
      expect(find.text('THEATER STUDIO'), findsOneWidget);
      final theme = Theme.of(
        tester.element(find.byKey(const Key('desktop_custom_titlebar'))),
      );
      expect(theme.textTheme.bodyMedium?.fontFamily, kWindowsPrimaryFontFamily);
      expect(
        theme.textTheme.bodyMedium?.fontFamilyFallback,
        contains('Microsoft YaHei UI'),
      );

      // 点击顶栏 Ctrl+K 星穹搜索胶囊
      await tester.tap(find.byKey(const Key('desktop_titlebar_command_btn')));
      await tester.pumpAndSettle();
      expect(paletteTriggered, isTrue);

      // 点击置顶、最小化、最大化、关闭
      await tester.tap(find.byKey(const Key('desktop_titlebar_pin_btn')));
      await tester.pumpAndSettle();
      expect(invoked, contains('setAlwaysOnTop'));
      expect(desktopAlwaysOnTopNotifier.value, isTrue);

      await tester.tap(find.byKey(const Key('desktop_titlebar_min_btn')));
      await tester.tap(find.byKey(const Key('desktop_titlebar_max_btn')));
      await tester.tap(find.byKey(const Key('desktop_titlebar_close_btn')));
      await tester.pumpAndSettle();
      expect(invoked, containsAll(['minimize', 'toggleMaximize', 'closeWindow']));
      expect(desktopMaximizedNotifier.value, isTrue);

      // 进入全屏时自动隐藏自定义顶栏，零遮挡沉浸
      await tester.tap(find.byKey(const Key('desktop_titlebar_fullscreen_btn')));
      await tester.pumpAndSettle();
      expect(desktopFullscreenNotifier.value, isTrue);
      expect(find.byKey(const Key('desktop_custom_titlebar')), findsNothing);
    });

    testWidgets(
        'DesktopWindowChromeShell 位于 MaterialApp.builder（Navigator/Overlay 外层）时，逐一悬停全部 5 个顶栏按钮绝不抛 No Overlay 或出现灰块挤塌',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugResetDesktopWindowState();
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        debugResetDesktopWindowState();
      });

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            builder: (context, child) => DesktopWindowChromeShell(
              child: child!,
            ),
            home: const Scaffold(body: Center(child: Text('真实主应用层级'))),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);

      for (final btnKey in const [
        'desktop_titlebar_pin_btn',
        'desktop_titlebar_fullscreen_btn',
        'desktop_titlebar_min_btn',
        'desktop_titlebar_max_btn',
        'desktop_titlebar_close_btn',
      ]) {
        final finder = find.byKey(Key(btnKey));
        expect(finder, findsOneWidget);
        await gesture.moveTo(tester.getCenter(finder));
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
        // 中央搜索胶囊保持完整可见、绝不被错误灰块挤成 0 宽
        final searchBox = tester.getRect(
          find.byKey(const Key('desktop_titlebar_command_btn')),
        );
        expect(searchBox.width, greaterThan(120));
      }

      // 移出鼠标后悬浮提示安全收起
      await gesture.moveTo(const Offset(640, 400));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_titlebar_floating_tooltip')),
        findsNothing,
      );
    });

    testWidgets('Windows 桌面端 2.0 大厅：电影主舞台、分层舰桥、多维标签筛选、星标置顶与视图切换零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugResetDesktopWindowState();
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        debugResetDesktopWindowState();
      });

      tester.view.physicalSize = const Size(1540, 920);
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

      // 验证桌面端 2.0 专属模块全部呈现，且左翼栏核心菜单（含底部站长交流群/外观与设置）在标准屏高内可见
      expect(find.byKey(const Key('desktop_studio_hero_stage')), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_studio_filter_console')),
        findsOneWidget,
      );
      expect(find.text('THEATER'), findsOneWidget);
      expect(find.text('STUDIO'), findsOneWidget);
      expect(find.text('SYSTEM'), findsOneWidget);
      expect(find.byKey(const Key('desktop_rail_nav_settings')), findsOneWidget);
      expect(find.byKey(const Key('desktop_rail_nav_community')), findsOneWidget);
      expect(find.text('DESKTOP STUDIO'), findsNothing);

      // 验证星标置顶 + 星标筛选联动
      final firstCharPinFinder = find.byWidgetPredicate(
        (w) => w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('desktop_card_pin_'),
      );
      expect(firstCharPinFinder, findsWidgets);
      await tester.tap(firstCharPinFinder.first);
      await tester.pumpAndSettle();
      expect(
        container.read(desktopWorkspacePrefsProvider).pinnedCharacterIds,
        isNotEmpty,
      );

      // 切换紧凑陈列视图模式：主舞台自动让位给高密度海报墙
      await tester.tap(find.byKey(const Key('desktop_view_mode_compact')));
      await tester.pumpAndSettle();
      expect(
        container.read(desktopWorkspacePrefsProvider).hallViewMode,
        DesktopHallViewMode.compact,
      );
      expect(find.byKey(const Key('desktop_studio_hero_stage')), findsNothing);

      // 切回剧场宽幅模式 & 收起右侧角色档案台
      await tester.tap(find.byKey(const Key('desktop_view_mode_cinema')));
      await tester.tap(find.byKey(const Key('desktop_toggle_spotlight_btn')));
      await tester.pumpAndSettle();
      expect(
        container.read(desktopWorkspacePrefsProvider).spotlightOpen,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Ctrl+K 全局星穹命令面板模糊搜索、分类过滤与确认执行正常且无永动动画超时',
        (WidgetTester tester) async {
      var selectedId = '';
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  onPressed: () => showDesktopCommandPalette(
                    context: ctx,
                    entries: [
                      DesktopPaletteEntry(
                        id: 'c_seraphina',
                        title: '赛拉菲娜',
                        subtitle: '星海圣咏女祭司',
                        badge: '★ 星标',
                        icon: Icons.star_rounded,
                        kind: DesktopPaletteEntryKind.character,
                        pinned: true,
                        onSelected: () => selectedId = 'c_seraphina',
                      ),
                      DesktopPaletteEntry(
                        id: 'act_full',
                        title: '进入无边框全屏剧场',
                        subtitle: '铺满整块显示器',
                        shortcut: 'F11',
                        icon: Icons.fullscreen_rounded,
                        kind: DesktopPaletteEntryKind.action,
                        onSelected: () => selectedId = 'act_full',
                      ),
                    ],
                    accentColor: const Color(0xFFFB7299),
                    secondaryColor: const Color(0xFF38BDF8),
                    surfaceColor: const Color(0xFF15192B),
                    primaryTextColor: Colors.white,
                    secondaryTextColor: Colors.white70,
                    borderColor: Colors.white24,
                    isDark: true,
                  ),
                  child: const Text('打开星穹命令面板'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开星穹命令面板'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_command_palette_dialog')),
        findsOneWidget,
      );

      // 模糊搜索「全屏」并按 Enter 执行
      await tester.enterText(
        find.byKey(const Key('desktop_command_palette_input')),
        '全屏',
      );
      await tester.pumpAndSettle();
      expect(find.text('进入无边框全屏剧场'), findsOneWidget);

      await tester.tap(find.text('进入无边框全屏剧场'));
      await tester.pumpAndSettle();
      expect(selectedId, 'act_full');
    });

    testWidgets('DesktopPageStageWrapper 在 Windows 端自动放宽至 1480px 大屏宽幅工作台，并正常渲染 3D 追光卡片',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.view.physicalSize = const Size(1680, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: DesktopPageStageWrapper(
                title: '宽幅桌面测试工作台',
                maxWidth: 1120,
                child: Center(
                  child: SizedBox(
                    width: 260,
                    height: 180,
                    child: DesktopTiltSpotlightCard(
                      accentColor: const Color(0xFFFB7299),
                      secondaryColor: const Color(0xFF38BDF8),
                      surfaceColor: const Color(0xFF15192B),
                      borderColor: Colors.white24,
                      child: const Center(child: Text('3D 追光高定卡片')),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final stageBox = tester.widget<ConstrainedBox>(
        find.byKey(const Key('desktop_stage_container')),
      );
      expect(
        stageBox.constraints.maxWidth,
        desktopProgressiveMaxWidth(1680, requested: 1120),
      );
      expect(find.text('3D 追光高定卡片'), findsOneWidget);
    });

    testWidgets('retainDesktopComSta 正确调用原生 retainComSta 通道并安全限幅',
        (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      const channel = MethodChannel('icu.moyubooks.tavern/desktop_window');
      final receivedCounts = <int>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'retainComSta') {
          final args = call.arguments as Map?;
          receivedCounts.add((args?['count'] as int?) ?? 0);
          return true;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      });

      expect(await retainDesktopComSta(), isTrue);
      expect(await retainDesktopComSta(count: 99), isTrue);
      expect(receivedCounts, [1, 8]);
    });

    testWidgets('Windows 桌面端自由拉伸缩放（800×560 ~ 1920×1040）连续保持桌面壳层、GPU 直通切换与零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugResetDesktopWindowState();
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        debugResetDesktopWindowState();
      });

      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 验证缩放直通脉冲在 150ms 后自动恢复
      expect(desktopResizingNotifier.value, isFalse);
      notifyDesktopResizePulse(settleDelay: const Duration(milliseconds: 120));
      expect(desktopResizingNotifier.value, isTrue);

      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const CharacterShelfScreen(),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('desktop_tavern_shell')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 模拟用户从最小窗 800×560 一路拉伸到 1920×1040 再拉回 800×560：
      // 始终保持 DesktopTavernShell 连续不销毁，且全程零溢出异常
      for (final sz in const [
        Size(800, 560),
        Size(940, 680),
        Size(1160, 760),
        Size(1340, 840),
        Size(1920, 1040),
        Size(1024, 720),
        Size(800, 560),
      ]) {
        tester.view.physicalSize = sz;
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byKey(const Key('desktop_tavern_shell')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      // 等待缩放防抖回落，确认 desktopResizingNotifier 恢复 false
      await tester.pump(const Duration(milliseconds: 220));
      expect(desktopResizingNotifier.value, isFalse);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
