import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/android_update.dart';
import 'package:tavern_app/core/router/app_router.dart';
import 'package:tavern_app/main.dart';

void main() {
  final hash = List.filled(64, 'a').join();
  const totalBytes = 50541363; // ~48.2 MB
  final release = {
    'build': 39,
    'size': totalBytes,
    'sha256': hash,
    'notes': {
      'title': '手机端后台更新升级',
      'summary': '下载移至手机通知栏，边玩边更不打断。',
      'added': ['新增通知栏实时已下载 MB 与当前网速显示'],
      'optimized': ['修复更新弹窗阻挡操作的问题'],
    },
  };

  Future<void> pushNativeEvent(
    WidgetTester tester,
    String method,
    Map<String, Object?> args,
  ) async {
    final encoded = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, args),
    );
    final completer = Completer<void>();
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'icu.moyubooks.tavern/update',
      encoded,
      (_) => completer.complete(),
    );
    await completer.future;
    await tester.pump();
  }

  test('识别酒馆域名发布的正式 APK 构建号、摘要、更新公告与进度格式化', () {
    final apk = ApkRelease.parse(release);
    expect(apk.build, 39);
    expect(apk.size, totalBytes);
    expect(apk.hash, hash);
    expect(apk.notes?.title, '手机端后台更新升级');
    expect(apk.notes?.added, ['新增通知栏实时已下载 MB 与当前网速显示']);
    expect(apk.notes?.optimized, ['修复更新弹窗阻挡操作的问题']);

    // 兼容不含 notes 的旧版清单
    final legacy = ApkRelease.parse({
      'build': 38,
      'size': 1048576,
      'sha256': hash,
    });
    expect(legacy.notes, isNull);

    expect(formatApkSizeMb(13002342), '12.4 MB');
    expect(formatApkDownloadSpeed(3774873), '3.6 MB/s');
    expect(formatApkDownloadSpeed(655360), '640 KB/s');
    expect(formatApkDownloadSpeed(0), '测速中…');
  });

  test('拒绝无效构建号、大小和摘要', () {
    for (final invalid in [
      {...release, 'build': 0},
      {...release, 'build': '39'},
      {...release, 'size': -1},
      {...release, 'sha256': null},
      {...release, 'sha256': 'sha256:$hash'},
    ]) {
      expect(() => ApkRelease.parse(invalid), throwsFormatException);
    }
  });

  testWidgets('无打扰后台更新全链路：展示更新公告、下载期间正常使用、同步MB与网速进度、完成后弹出安装提示',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    debugResetAndroidUpdateState();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      debugResetAndroidUpdateState();
    });

    const channel = MethodChannel('icu.moyubooks.tavern/update');
    var installedBuild = 40;
    var availableBuild = 41;
    var offline = true;
    var releaseRequests = 0;
    var bgDownloadStarts = 0;
    var installAttempts = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        switch (call.method) {
          case 'installedBuild':
            return installedBuild;
          case 'startBackgroundDownload':
            bgDownloadStarts++;
            expectSync(call.arguments, {
              'build': availableBuild,
              'size': totalBytes,
              'hash': hash,
            });
            return true;
          case 'cancelDownload':
            return true;
          case 'install':
            installAttempts++;
            return installAttempts > 1;
          default:
            throw MissingPluginException();
        }
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    await http.runWithClient(() async {
      // 1. 首次断网启动不弹窗，联网返回前台后弹出带「更新公告」的新版本提示
      await tester.pumpWidget(const ProviderScope(child: TavernApp()));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.byType(UpdateObserver), findsOneWidget);
      expect(releaseRequests, 1);
      expect(find.byType(AlertDialog), findsNothing);

      offline = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(releaseRequests, 2);
      expect(find.text('发现新版本 · Build #41'), findsOneWidget);
      expect(find.text('新增功能'), findsOneWidget);
      expect(find.text('新增通知栏实时已下载 MB 与当前网速显示'), findsOneWidget);
      expect(find.text('优化与修复'), findsOneWidget);
      expect(find.text('修复更新弹窗阻挡操作的问题'), findsOneWidget);

      // 2. 点击「后台更新」后弹窗立刻消失，完全不妨碍玩家继续进入酒馆和打开设置页
      await tester.tap(find.text('后台更新'));
      await tester.pumpAndSettle();
      expect(bgDownloadStarts, 1);
      expect(find.byType(AlertDialog), findsNothing);

      await tester.ensureVisible(find.text('游客免登录抢先体验'));
      await tester.tap(find.text('游客免登录抢先体验'));
      await tester.pumpAndSettle();
      final container =
          ProviderScope.containerOf(tester.element(find.byType(TavernApp)));
      container.read(appRouterProvider).go('/settings');
      await tester.pumpAndSettle();

      // 3. 原生通知栏回传实时已下载 MB 与下载速度，设置页同步无阻塞刷新
      await pushNativeEvent(tester, 'onProgress', {
        'build': 41,
        'downloadedBytes': 13002342, // 12.4 MB
        'totalBytes': totalBytes, // 48.2 MB
        'bytesPerSecond': 3774873, // 3.6 MB/s
        'stage': 'downloading',
      });
      await tester.pump();
      expect(find.text('后台下载更新中 · Build #41'), findsOneWidget);
      expect(find.text('已下载 12.4 MB / 48.2 MB · 3.6 MB/s'), findsOneWidget);

      // 4. 模拟中途断网失败不锁死，点击重试后继续下载并完成 -> 自动弹出安装确认弹窗
      await pushNativeEvent(tester, 'onFailed', {
        'build': 41,
        'message': '下载或校验中断，请检查网络后重试。',
      });
      await tester.pumpAndSettle();
      expect(find.text('下载或校验中断，请检查网络后重试。'), findsAtLeastNWidgets(1));
      expect(find.text('重试'), findsOneWidget);

      await startBackgroundApkUpdate(
        ApkRelease.parse({...release, 'build': 41}),
        installedBuild: installedBuild,
      );
      await tester.pump();
      expect(bgDownloadStarts, 2);

      await pushNativeEvent(tester, 'onCompleted', {
        'build': 41,
        'size': totalBytes,
        'hash': hash,
      });
      await tester.pumpAndSettle();
      expect(find.text('新版本已下载完成 · Build #41'), findsOneWidget);

      // 5. 首次点击「立即安装」未授未知来源权限 -> 友好引导「继续安装」-> 再次点击成功拉起安装器
      await tester.tap(find.text('立即安装'));
      await tester.pumpAndSettle();
      expect(find.textContaining('允许墨屿酒馆安装应用'), findsOneWidget);
      expect(find.text('继续安装'), findsOneWidget);

      await tester.tap(find.text('继续安装'));
      await tester.pumpAndSettle();
      expect(installAttempts, 2);
      expect(find.byType(AlertDialog), findsNothing);

      // 6. 已是最新版本、稍后忽略与离线报错回归
      installedBuild = 41;
      unawaited(checkApkUpdate(manual: true));
      await tester.pumpAndSettle();
      expect(find.text('当前已是最新版本（Build #41）'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      availableBuild = 42;
      unawaited(checkApkUpdate(manual: true));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 · Build #42'), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();

      final checkedRequests = releaseRequests;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(releaseRequests, checkedRequests);

      expect(find.text('检查应用更新'), findsOneWidget);
      offline = true;
      await tester.tap(find.text('检查应用更新'));
      await tester.pumpAndSettle();
      expect(find.text('暂时无法获取更新，请稍后重试。'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
        () => MockClient((request) async {
              expectSync(request.url.host, isNot(contains('github')));
              if (request.url.path != '/api/app/android/latest') {
                return http.Response('{}', 200);
              }
              expectSync(request.url.host, 'tavern.moyubooks.icu');
              expectSync(request.url.scheme, 'https');
              releaseRequests++;
              if (offline) return http.Response('{}', 503);
              return http.Response.bytes(
                  utf8.encode(jsonEncode({
                    ...release,
                    'build': availableBuild,
                  })),
                  200);
            }));
  });
}
