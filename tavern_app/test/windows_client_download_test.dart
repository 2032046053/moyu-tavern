import 'dart:io' show File;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/platform/desktop_window_helper.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/core/windows_update.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';

void main() {
  group('客户端下载中心与 Windows 桌面端第二阶段特性测试', () {
    test('WindowsReleaseInfo.tryParse 与 WindowsUpdateProgress 进度摘要校验', () {
      const validHash =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      expect(WindowsReleaseInfo.tryParse({'available': false}), isNull);
      expect(
        WindowsReleaseInfo.tryParse({
          'available': true,
          'build': 0,
          'installerSize': 1024,
          'installerSha256': validHash,
          'installerUrl': '/downloads/MoyuTavern-Setup-win64.exe',
        }),
        isNull,
      );

      final parsed = WindowsReleaseInfo.tryParse({
        'available': true,
        'build': 86,
        'installerSize': 52 * 1024 * 1024,
        'installerSha256': validHash,
        'installerUrl': '/api/app/windows/releases/86/$validHash.exe',
        'githubInstallerUrl':
            'https://github.com/moyubooks/moyu-tavern/releases/download/latest/MoyuTavern-Setup-win64.exe',
        'notes': {
          'title': '全端下载中心',
          'summary': '支持后台静默升级',
          'added': ['F11 全屏剧场'],
          'optimized': ['本地立绘缓存'],
        },
      });
      expect(parsed, isNotNull);
      expect(parsed!.build, 86);
      expect(parsed.notes?.title, '全端下载中心');

      final dl = WindowsUpdateProgress(
        stage: WindowsUpdateStage.downloading,
        release: parsed,
        downloadedBytes: 26 * 1024 * 1024,
        totalBytes: 52 * 1024 * 1024,
        bytesPerSecond: 4 * 1024 * 1024,
      );
      expect(dl.isBusy, isTrue);
      expect(dl.fraction, closeTo(0.5, 0.01));
      expect(dl.summary, contains('26.0 MB'));
      expect(dl.summary, contains('4.0 MB/s'));

      final ready = WindowsUpdateProgress(
        stage: WindowsUpdateStage.readyToInstall,
        release: parsed,
        installerPath: r'C:\Temp\MoyuTavern-Setup-86.exe',
      );
      expect(ready.isBusy, isFalse);
      expect(ready.summary, contains('Build #86'));
    });

    testWidgets('登录页宽屏提供顶栏与卡片双下载入口，点击打开双端下载中心且零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const AuthScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);

      expect(find.byKey(const Key('auth_top_download_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('auth_card_download_clients_btn')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('auth_top_download_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(
        find.byKey(const Key('client_download_sheet_panel')),
        findsOneWidget,
      );
      expect(find.text('墨屿酒馆 · 官方原生客户端'), findsOneWidget);
      expect(
        find.byKey(const Key('download_card_windows_installer')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('download_card_windows_portable')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('download_card_android_apk')),
        findsOneWidget,
      );
    });

    testWidgets('网页/非 Windows 端左翼栏与移动抽屉均包含客户端下载入口，可正常唤起双端下载中心',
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
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const CharacterShelfScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 网页/非 Windows 端左翼栏提供下载中心入口
      expect(find.byKey(const Key('desktop_rail_nav_download')), findsOneWidget);
      expect(find.text('Win/APK'), findsOneWidget);

      // 切换至手机尺寸并打开左侧抽屉，滚动并验证移动端下载入口可正常唤起下载中心
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open_left_drawer_avatar')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final drawerDownloadFinder =
          find.byKey(const Key('mobile_drawer_download_clients'));
      final drawerScrollable = find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        drawerDownloadFinder,
        180,
        scrollable: drawerScrollable,
      );
      await tester.pumpAndSettle();
      expect(drawerDownloadFinder, findsOneWidget);

      await tester.tap(drawerDownloadFinder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('client_download_sheet_panel')),
        findsOneWidget,
      );
    });

    testWidgets('Windows 原生桌面端展示全屏剧场按钮，并在左翼栏、窄窗抽屉与登录页隐藏多余的下载客户端入口',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      desktopFullscreenNotifier.value = false;

      const channel = MethodChannel('icu.moyubooks.tavern/desktop_window');
      var nativeFullscreen = false;
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'toggleFullscreen') {
          nativeFullscreen = !nativeFullscreen;
          return nativeFullscreen;
        }
        if (call.method == 'setFullscreen') {
          nativeFullscreen =
              (call.arguments as Map?)?['fullscreen'] == true;
          return nativeFullscreen;
        }
        return nativeFullscreen;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        desktopFullscreenNotifier.value = false;
      });

      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. Windows 客户端登录页不显示下载客户端按钮
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const AuthScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('auth_top_download_btn')), findsNothing);
      expect(
        find.byKey(const Key('auth_card_download_clients_btn')),
        findsNothing,
      );

      // 2. Windows 客户端大厅左翼栏隐藏下载客户端，并保留全屏剧场按钮
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const CharacterShelfScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.byKey(const Key('desktop_rail_nav_download')), findsNothing);
      expect(find.text('Win/APK'), findsNothing);
      expect(
        find.byKey(const Key('desktop_rail_fullscreen_btn')),
        findsOneWidget,
      );
      expect(find.byTooltip('无边框全屏剧场 (F11)'), findsOneWidget);

      // 点击切换全屏按钮后通过 MethodChannel 通知 Win32 层并联动状态与提示文案
      await tester.tap(find.byKey(const Key('desktop_rail_fullscreen_btn')));
      await tester.pumpAndSettle();
      expect(calls, contains('toggleFullscreen'));
      expect(desktopFullscreenNotifier.value, isTrue);
      expect(find.byTooltip('退出全屏 (Esc)'), findsOneWidget);

      // 3. Windows 客户端拉窄窗口打开侧滑抽屉也不再出现下载客户端
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open_left_drawer_avatar')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('mobile_drawer_download_clients')),
        findsNothing,
      );
    });

    testWidgets('Windows 桌面端设置页展示检查更新与本地动态立绘磁盘缓存，隐藏多余的下载客户端入口且零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const AppSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(
        find.byKey(const Key('settings_windows_update_tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_windows_media_cache_tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_download_clients_tile')),
        findsNothing,
      );
    });

    testWidgets(
      'Windows 桌面端更新通道彻底隔离：尊重 notifyAuto 静默开关、固定桌面端标题并持久化跳过此版本',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        debugResetWindowsUpdateState();
        const validHash =
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

        final silentRelease = WindowsReleaseInfo.tryParse({
          'available': true,
          'build': 87,
          'installerSize': 58 * 1024 * 1024,
          'installerSha256': validHash,
          'installerUrl': '/downloads/MoyuTavern-Setup-win64.exe',
          'notifyAuto': false,
          'notes': {
            'title': '纯平板适配同步构建',
            'summary': '桌面端无需弹窗',
          },
        })!;
        expect(silentRelease.notifyAuto, isFalse);
        expect(
          shouldPromptWindowsAutoUpdate(
            currentBuild: 85,
            latest: silentRelease,
            skippedBuild: 0,
          ),
          isFalse,
        );

        final activeRelease = WindowsReleaseInfo.tryParse({
          'available': true,
          'build': 88,
          'installerSize': 58 * 1024 * 1024,
          'installerSha256': validHash,
          'installerUrl': '/downloads/MoyuTavern-Setup-win64.exe',
          'notifyAuto': true,
          'notes': {
            'title': 'Windows 桌面端剧场优化',
            'summary': '优化全屏与缓存体验',
            'added': ['新增跳过此版本记忆'],
          },
        })!;
        expect(
          shouldPromptWindowsAutoUpdate(
            currentBuild: 85,
            latest: activeRelease,
            skippedBuild: 0,
          ),
          isTrue,
        );
        expect(
          shouldPromptWindowsAutoUpdate(
            currentBuild: 85,
            latest: activeRelease,
            skippedBuild: 88,
          ),
          isFalse,
        );

        // 渲染真实 Windows 更新弹窗：标题固定明确带「Windows 桌面端」，点击「跳过此版本」写入持久化记录
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () => showDialog<void>(
                      context: ctx,
                      builder: (dCtx) => buildWindowsUpdateDialog(
                        dCtx,
                        activeRelease,
                        currentBuild: 85,
                      ),
                    ),
                    child: const Text('打开桌面更新弹窗'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开桌面更新弹窗'));
        await tester.pumpAndSettle();

        expect(find.text('发现 Windows 桌面端新版本（Build #88）'), findsOneWidget);
        expect(find.text('Windows 桌面端剧场优化'), findsOneWidget);
        expect(
          find.byKey(const Key('win_update_skip_build_btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('win_update_skip_build_btn')));
        await tester.pumpAndSettle();
        expect(await getSkippedWindowsUpdateBuild(), 88);
      },
    );

    test('Windows 安装脚本与更新启动器严格保持免管理员用户级 64 位安装与二次元高定视觉配置', () {
      final iss = File('windows/installer/moyu_tavern.iss').readAsStringSync();
      expect(iss, contains('PrivilegesRequired=lowest'));
      expect(iss, contains('PrivilegesRequiredOverridesAllowed=commandline'));
      expect(iss, contains('ArchitecturesAllowed=x64compatible'));
      expect(iss, contains('ArchitecturesInstallIn64BitMode=x64compatible'));
      expect(iss, contains('WizardStyle=modern dark polar includetitlebar'));
      expect(iss, contains('WizardImageFile=wizard_banner.png'));
      expect(iss, contains('WizardSmallImageFile=wizard_small.png'));
      expect(iss, contains('ChineseSimplified.isl'));
      expect(iss, contains('IsDirWritable'));
      expect(iss, contains('PickWritableUserDir'));
      expect(iss, isNot(contains('PrivilegesRequired=admin')));

      expect(File('windows/installer/wizard_banner.png').existsSync(), isTrue);
      expect(File('windows/installer/wizard_small.png').existsSync(), isTrue);
      expect(
        File('windows/installer/ChineseSimplified.isl').existsSync(),
        isTrue,
      );

      final launcher = File('lib/core/platform/windows_installer_io.dart')
          .readAsStringSync();
      expect(launcher, contains("'/CURRENTUSER'"));
      expect(launcher, contains("'/CLOSEAPPLICATIONS'"));

      final runnerMain = File('windows/runner/main.cpp').readAsStringSync();
      expect(
        runnerMain,
        contains(r'L"\u58A8\u5C7F\u9152\u9986 \u00B7 Moyu Tavern"'),
      );
      final runnerCmake =
          File('windows/runner/CMakeLists.txt').readAsStringSync();
      expect(runnerCmake, contains('/utf-8'));
    });
  });
}
