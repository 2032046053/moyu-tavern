import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/settings/presentation/theme_garb_store_view.dart';
import 'package:tavern_app/shared/widgets/desktop_command_palette.dart';

void main() {
  group('Windows 无边框全屏按 Esc 退出不弹原生标题栏回归校验', () {
    test('Win32Window::SetFullscreen 退出全屏必须先重置 is_fullscreen_=false 再恢复样式与窗口位置', () {
      final cppFile = File('windows/runner/win32_window.cpp');
      expect(cppFile.existsSync(), isTrue);
      final src = cppFile.readAsStringSync();

      final fnStart = src.indexOf('bool Win32Window::SetFullscreen(bool fullscreen)');
      expect(fnStart, greaterThanOrEqualTo(0));
      final fnEnd = src.indexOf('void Win32Window::SaveCurrentPlacement()', fnStart);
      expect(fnEnd, greaterThan(fnStart));
      final fnBody = src.substring(fnStart, fnEnd);

      // 定位 else 分支（退出全屏路径），去除行注释再校验真实语句先后顺序
      final elseIdx = fnBody.indexOf('} else {');
      expect(elseIdx, greaterThan(0));
      final exitBranch = fnBody
          .substring(elseIdx)
          .replaceAll(RegExp(r'//[^\n]*'), '');

      final resetFlagIdx = exitBranch.indexOf('is_fullscreen_ = false;');
      final restoreStyleIdx =
          exitBranch.indexOf('SetWindowLongPtr(window_handle_, GWL_STYLE');
      final restorePlacementIdx =
          exitBranch.indexOf('SetWindowPlacement(window_handle_');
      final frameChangedIdx = exitBranch.indexOf('SWP_FRAMECHANGED');

      expect(resetFlagIdx, greaterThan(0));
      expect(restoreStyleIdx, greaterThan(resetFlagIdx));
      expect(restorePlacementIdx, greaterThan(resetFlagIdx));
      expect(frameChangedIdx, greaterThan(resetFlagIdx));
      expect(exitBranch.contains('UpdateTheme(window_handle_);'), isTrue);

      // 同时校验 WM_NCPAINT 始终返回 0 阻止经典 Win32 非客户区绘制渗出
      final ncPaintStart = src.indexOf('case WM_NCPAINT:');
      expect(ncPaintStart, greaterThan(0));
      final ncPaintSlice = src.substring(ncPaintStart, ncPaintStart + 180);
      expect(ncPaintSlice.contains('return 0;'), isTrue);
      expect(ncPaintSlice.contains('if (!is_fullscreen_)'), isFalse);
    });
  });

  group('P2-2 装扮商店「撤销换装」闭环测试', () {
    testWidgets('换装后点击提示条「撤销」可一键切回上一套主题', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      const initialPreset = TavernThemePreset.bilibiliSakura;
      const targetPreset = TavernThemePreset.moonlitCathedral;
      container.read(uiPreferencesProvider.notifier).setPreset(initialPreset);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, __) {
              final preset = ref.watch(uiPreferencesProvider).preset;
              return MaterialApp(
                theme: buildTavernTheme(preset),
                home: const Scaffold(body: ThemeGarbStoreView()),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到「1080P 场景 (5)」打开目标主题试穿预览并点击「立即换装」
      await tester.tap(find.text('1080P 场景 (5)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(targetPreset.fullTitle));
      await tester.pumpAndSettle();
      expect(find.text('试穿预览中'), findsOneWidget);

      await tester.tap(find.text('立即换装').last);
      await tester.pumpAndSettle();
      expect(container.read(uiPreferencesProvider).preset, targetPreset);

      // 底部提示条出现「撤销」按钮，点击后恢复原主题
      expect(find.text('撤销'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(container.read(uiPreferencesProvider).preset, initialPreset);
      expect(tester.takeException(), isNull);
    });
  });

  group('P2-3 Ctrl+K 命令面板 Tab 切分类、最近使用置顶与危险操作二次确认测试', () {
    setUp(() {
      DesktopCommandPaletteRecents.instance.resetForTest();
    });

    tearDown(() {
      DesktopCommandPaletteRecents.instance.resetForTest();
    });

    test('DesktopCommandPaletteRecents 按 MRU 去重排序并上限 8 条', () {
      for (var i = 1; i <= 10; i++) {
        DesktopCommandPaletteRecents.instance.record('cmd_$i');
      }
      expect(DesktopCommandPaletteRecents.instance.recentIds.length, 8);
      expect(DesktopCommandPaletteRecents.instance.recentIds.first, 'cmd_10');
      expect(DesktopCommandPaletteRecents.instance.contains('cmd_1'), isFalse);

      DesktopCommandPaletteRecents.instance.record('cmd_5');
      expect(DesktopCommandPaletteRecents.instance.recentIds.first, 'cmd_5');
      expect(
        DesktopCommandPaletteRecents.instance.recentBoost('cmd_5'),
        greaterThan(DesktopCommandPaletteRecents.instance.recentBoost('cmd_10')),
      );
    });

    testWidgets('Tab 循环切分类且 requiresConfirmation 指令弹出二次确认保护',
        (WidgetTester tester) async {
      var dangerExecuted = 0;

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
                        id: 'c_1',
                        title: '白露·绯羽',
                        subtitle: '九尾狐仙',
                        icon: Icons.person_rounded,
                        kind: DesktopPaletteEntryKind.character,
                        onSelected: () {},
                      ),
                      DesktopPaletteEntry(
                        id: 'wb_1',
                        title: '青丘世界书',
                        subtitle: '东方玄幻设定',
                        icon: Icons.menu_book_rounded,
                        kind: DesktopPaletteEntryKind.worldbook,
                        onSelected: () {},
                      ),
                      DesktopPaletteEntry(
                        id: 'act_danger',
                        title: '清空当前会话记录',
                        subtitle: '高影响指令',
                        icon: Icons.delete_forever_rounded,
                        kind: DesktopPaletteEntryKind.action,
                        requiresConfirmation: true,
                        confirmationMessage: '确认清空所有聊天记录？',
                        onSelected: () => dangerExecuted++,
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
                  child: const Text('打开面板'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开面板'));
      await tester.pumpAndSettle();
      expect(find.text('共 3 项'), findsOneWidget);

      // 按一次 Tab 切到「角色」分类（仅 1 项）
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(find.text('共 1 项'), findsOneWidget);
      expect(find.text('白露·绯羽'), findsOneWidget);

      // 再按 3 次 Tab：世界书 -> 导航 -> 指令（仅 1 项：清空当前会话记录）
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(find.text('清空当前会话记录'), findsOneWidget);

      // 点击高影响指令先弹出确认弹窗，点「取消」不会执行
      await tester.tap(find.text('清空当前会话记录'));
      await tester.pumpAndSettle();
      expect(find.text('确认清空所有聊天记录？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(dangerExecuted, 0);

      // 再次点击并点「确认执行」，成功触发并记入最近使用
      await tester.tap(find.text('清空当前会话记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认执行'));
      await tester.pumpAndSettle();
      expect(dangerExecuted, 1);
      expect(
        DesktopCommandPaletteRecents.instance.contains('act_danger'),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
