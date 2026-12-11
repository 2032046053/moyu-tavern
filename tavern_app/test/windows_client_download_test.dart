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

    testWidgets('桌面左翼栏与移动抽屉均包含客户端下载入口，Windows 端额外展示全屏剧场切换按钮',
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

      // 左翼栏下载中心入口 + Windows 专属全屏剧场按钮
      expect(find.byKey(const Key('desktop_rail_nav_download')), findsOneWidget);
      expect(find.text('Win/APK'), findsOneWidget);
      expect(
        find.byKey(const Key('desktop_rail_fullscreen_btn')),
        findsOneWidget,
      );
      expect(find.text('全屏剧场 (F11)'), findsOneWidget);

      // 点击切换全屏按钮后通过 MethodChannel 通知 Win32 层并联动状态与文案
      await tester.tap(find.byKey(const Key('desktop_rail_fullscreen_btn')));
      await tester.pumpAndSettle();
      expect(calls, contains('toggleFullscreen'));
      expect(desktopFullscreenNotifier.value, isTrue);
      expect(find.text('退出全屏 (Esc)'), findsOneWidget);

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

    testWidgets('Windows 桌面端设置页展示检查更新、本地动态立绘磁盘缓存与双端下载入口且零溢出',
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
        findsOneWidget,
      );
    });
  });
}
