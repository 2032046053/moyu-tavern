import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/android_update.dart';
import 'package:tavern_app/core/platform/desktop_window_chrome.dart';
import 'package:tavern_app/core/platform/windows_installer_io.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/core/windows_update.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';
import 'package:tavern_app/features/settings/presentation/update_changelog_sheet.dart';

void main() {
  final validHash = List.filled(64, 'c').join();

  group('更新功能深度打磨全链路回归测试', () {
    test('1. ETA 剩余时间格式化、Android 跳过版本判断与 Windows 升级后首启欢迎检测', () async {
      SharedPreferences.setMockInitialValues({});
      expect(formatUpdateEta(0, 1024), '');
      expect(formatUpdateEta(1024, 0), '');
      expect(formatUpdateEta(15 * 1024 * 1024, 1024 * 1024), '剩余约 15 秒');
      expect(formatUpdateEta(125 * 1024 * 1024, 1024 * 1024), '剩余约 2 分 5 秒');
      expect(formatUpdateEta(120 * 1024 * 1024, 1024 * 1024), '剩余约 2 分钟');

      final apk = ApkRelease(154, 48 * 1024 * 1024, validHash);
      expect(
        shouldPromptAndroidAutoUpdate(
          installedBuild: 153,
          latest: apk,
          skippedBuild: 0,
        ),
        isTrue,
      );
      expect(
        shouldPromptAndroidAutoUpdate(
          installedBuild: 153,
          latest: apk,
          skippedBuild: 154,
        ),
        isFalse,
      );

      await setSkippedAndroidUpdateBuild(154);
      expect(await getSkippedAndroidUpdateBuild(), 154);
      await clearSkippedAndroidUpdateBuild();
      expect(await getSkippedAndroidUpdateBuild(), 0);

      // 首次记录构建号不弹窗，同版本不弹窗，检测到构建号递增返回 true
      expect(await notifyIfJustUpgradedWindowsBuild(currentBuild: 153), isFalse);
      expect(await notifyIfJustUpgradedWindowsBuild(currentBuild: 153), isFalse);
      expect(await notifyIfJustUpgradedWindowsBuild(currentBuild: 154), isTrue);
    });

    test('2. Windows 断点续传引擎在 SHA-256 校验前精准触发 onVerifying 回调', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempDir = await Directory.systemTemp.createTemp('moyu_verify_cb_');
      addTearDown(() async {
        HttpOverrides.global = prevOverrides;
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final payload = List<int>.generate(64 * 1024, (i) => (i * 19 + 7) & 0xFF);
      final digest = sha256.convert(payload).toString();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        req.response.add(payload);
        await req.response.close();
      });

      var verifyingCalls = 0;
      final target = File('${tempDir.path}${Platform.pathSeparator}win.exe');
      final outcome = await downloadFileWithResume(
        urls: ['http://127.0.0.1:${server.port}/win.exe'],
        targetFile: target,
        expectedSize: payload.length,
        expectedSha256: digest,
        onProgress: (_, __, ___) {},
        onVerifying: () => verifyingCalls++,
      );
      expect(outcome.isSuccess, isTrue);
      expect(verifyingCalls, 1);
    });

    testWidgets(
      '3. Windows 顶栏零遮挡更新进度胶囊全状态流转 + 点击唤起进度与暂停弹窗',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        debugResetWindowsUpdateState();
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          debugResetWindowsUpdateState();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final rel = WindowsReleaseInfo(
          build: 154,
          installerSize: 60 * 1024 * 1024,
          installerSha256: validHash,
          installerUrl: '/downloads/MoyuTavern-Setup-win64.exe',
          notes: const ApkReleaseNotes(
            title: '桌面端更新打磨',
            summary: '支持顶栏实时进度胶囊与随时暂停留断点。',
            added: ['新增顶栏更新进度胶囊'],
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              navigatorKey: updateNavigatorKey,
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              builder: (context, child) => DesktopWindowChromeShell(
                child: child!,
              ),
              home: const Scaffold(body: Center(child: Text('主舞台'))),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // idle 态完全隐藏，0 占位
        expect(find.byKey(const Key('desktop_titlebar_update_pill')), findsNothing);

        // downloading 态显示 50%，点击弹出进度与暂停控制框
        windowsUpdateProgress.value = WindowsUpdateProgress(
          stage: WindowsUpdateStage.downloading,
          release: rel,
          downloadedBytes: 30 * 1024 * 1024,
          totalBytes: 60 * 1024 * 1024,
          bytesPerSecond: 3 * 1024 * 1024,
          resumable: true,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_titlebar_update_pill')), findsOneWidget);
        expect(find.text('50%'), findsOneWidget);

        await tester.tap(find.byKey(const Key('desktop_titlebar_update_pill')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('windows_download_progress_dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('剩余约 10 秒'), findsOneWidget);
        expect(find.byKey(const Key('windows_pause_download_btn')), findsOneWidget);
        await tester.tap(find.byKey(const Key('windows_pause_download_btn')));
        await tester.pumpAndSettle();

        // verifying 态显示「校验中」
        windowsUpdateProgress.value = WindowsUpdateProgress(
          stage: WindowsUpdateStage.verifying,
          release: rel,
          downloadedBytes: 60 * 1024 * 1024,
          totalBytes: 60 * 1024 * 1024,
        );
        await tester.pump();
        expect(find.text('校验中'), findsOneWidget);

        // failed + resumable 态显示「续传 50%」
        windowsUpdateProgress.value = WindowsUpdateProgress(
          stage: WindowsUpdateStage.failed,
          release: rel,
          downloadedBytes: 30 * 1024 * 1024,
          totalBytes: 60 * 1024 * 1024,
          resumable: true,
        );
        await tester.pump();
        expect(find.text('续传 50%'), findsOneWidget);

        // readyToInstall 态显示「安装 #154」
        windowsUpdateProgress.value = WindowsUpdateProgress(
          stage: WindowsUpdateStage.readyToInstall,
          release: rel,
          downloadedBytes: 60 * 1024 * 1024,
          totalBytes: 60 * 1024 * 1024,
          installerPath: r'C:\Temp\MoyuTavern-Setup.exe',
        );
        await tester.pump();
        expect(find.text('安装 #154'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '4. Android 跳过此版本持久化、暂停保留断点以及本地已下完 APK 秒弹安装提示',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        debugResetAndroidUpdateState();
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          debugResetAndroidUpdateState();
        });

        const channel = MethodChannel('icu.moyubooks.tavern/update');
        const pkgSize = 40 * 1024 * 1024;
        var partialReturn = 0;
        bool? lastDeletePartial;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            switch (call.method) {
              case 'installedBuild':
                return 153;
              case 'getPartialBytes':
                return partialReturn;
              case 'cancelDownload':
                lastDeletePartial =
                    (call.arguments as Map?)?['deletePartial'] as bool?;
                return true;
              default:
                return true;
            }
          },
        );
        addTearDown(() => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null));

        await http.runWithClient(
          () async {
            await tester.pumpWidget(
              MaterialApp(
                navigatorKey: updateNavigatorKey,
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: const Scaffold(body: Center(child: Text('Android 首页'))),
              ),
            );
            await tester.pumpAndSettle();

            // 1) 手动检查弹出公告，点「跳过此版本」落盘记录
            unawaited(checkApkUpdate(manual: true));
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('android_update_skip_build_btn')),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('android_update_browser_download_btn')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const Key('android_update_skip_build_btn')),
            );
            await tester.pumpAndSettle();
            expect(await getSkippedAndroidUpdateBuild(), 154);

            // 2) 暂停下载保留断点分片（deletePartial == false），不归零
            final rel = ApkRelease(154, pkgSize, validHash);
            apkUpdateProgress.value = ApkUpdateProgress(
              stage: ApkUpdateStage.downloading,
              release: rel,
              installedBuild: 153,
              downloadedBytes: 16 * 1024 * 1024,
              totalBytes: pkgSize,
              bytesPerSecond: 2 * 1024 * 1024,
            );
            await pauseBackgroundApkUpdate();
            expect(lastDeletePartial, isFalse);
            expect(apkUpdateProgress.value.resumable, isTrue);
            expect(apkUpdateProgress.value.downloadedBytes, 16 * 1024 * 1024);

            // 彻底取消时 deletePartial == true 且重置为 idle
            await cancelBackgroundApkUpdate(deletePartial: true);
            expect(lastDeletePartial, isTrue);
            expect(apkUpdateProgress.value.stage, ApkUpdateStage.idle);

            // 3) 若本地已完整下载并校验通过（getPartialBytes == size），手动检查直接弹安装确认框
            partialReturn = pkgSize;
            unawaited(checkApkUpdate(manual: true));
            await tester.pumpAndSettle();
            expect(find.text('新版本已下载完成 · Build #154'), findsOneWidget);
            expect(apkUpdateProgress.value.stage, ApkUpdateStage.readyToInstall);
            expect(tester.takeException(), isNull);
          },
          () => MockClient((req) async {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'build': 154,
                  'size': pkgSize,
                  'sha256': validHash,
                  'notes': {
                    'title': '安卓更新体验升级',
                    'summary': '支持跳过版本与秒装缓存包。',
                    'added': ['新增跳过此版本记忆'],
                  },
                }),
              ),
              200,
            );
          }),
        );
      },
    );

    testWidgets(
      '5. 设置页展示恢复跳过版本入口与「版本更新日志与公告」双端切换面板（360px 窄屏零溢出）',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({
          'moyu_win_skipped_update_build': 154,
        });
        debugResetWindowsUpdateState();
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(360, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          debugResetWindowsUpdateState();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              navigatorKey: updateNavigatorKey,
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const AppSettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 设置页展示恢复被忽略版本的入口并可一键清除
        expect(
          find.byKey(const Key('settings_clear_skipped_update_btn')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('settings_clear_skipped_update_btn')),
        );
        await tester.pumpAndSettle();
        expect(await getSkippedWindowsUpdateBuild(), 0);
        expect(
          find.byKey(const Key('settings_clear_skipped_update_btn')),
          findsNothing,
        );

        // 打开版本更新日志弹窗并验证双端切换零溢出
        expect(
          find.byKey(const Key('settings_update_changelog_tile')),
          findsOneWidget,
        );
        final ctx = tester.element(find.byType(AppSettingsScreen));
        unawaited(
          showAppChangelogSheet(
            ctx,
            preferredPlatform: 'windows',
            initialWindowsEntries: [
              ReleaseChangelogEntry(
                build: 154,
                size: 55 * 1024 * 1024,
                sha256: validHash,
                isLatest: true,
                notes: const ApkReleaseNotes(
                  title: '桌面更新体验打磨',
                  summary: '顶栏实时胶囊与更新日志中心上线。',
                  added: ['新增顶栏更新进度胶囊'],
                  optimized: ['升级前自动释放子进程文件锁'],
                ),
              ),
            ],
            initialAndroidEntries: [
              ReleaseChangelogEntry(
                build: 154,
                size: 48 * 1024 * 1024,
                sha256: validHash,
                isLatest: true,
                notes: const ApkReleaseNotes(
                  title: '安卓更新体验打磨',
                  summary: '支持跳过此版本与暂停保留断点。',
                  added: ['新增跳过此版本持久化'],
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app_changelog_sheet_panel')), findsOneWidget);
        expect(find.text('桌面更新体验打磨'), findsOneWidget);

        await tester.tap(find.byKey(const Key('changelog_tab_android')));
        await tester.pumpAndSettle();
        expect(find.text('安卓更新体验打磨'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
