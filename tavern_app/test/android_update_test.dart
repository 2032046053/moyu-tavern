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
  final asset = {
    'name': 'moyu-tavern-latest.apk',
    'size': 100,
    'state': 'uploaded',
    'digest': 'sha256:$hash'
  };
  final release = {
    'name': '墨屿酒馆 (Build #39)',
    'tag_name': 'latest',
    'draft': false,
    'prerelease': true,
    'assets': [asset]
  };

  test('识别滚动发布的正式 APK 构建号与摘要', () {
    final apk = ApkRelease.parse(release);
    expect(apk.build, 39);
    expect(apk.size, 100);
    expect(apk.hash, hash);
  });

  test('忽略草稿和缺少有效摘要的发布', () {
    expect(() => ApkRelease.parse({...release, 'draft': true}),
        throwsFormatException);
    expect(
        () => ApkRelease.parse({
              ...release,
              'assets': [
                {...asset, 'digest': null}
              ]
            }),
        throwsFormatException);
  });

  testWidgets('应用启动、联网恢复、下载安装及手动检查更新', (tester) async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    const channel = MethodChannel('icu.moyubooks.tavern/update');
    var installedBuild = 40;
    var availableBuild = 41;
    var offline = true;
    var releaseRequests = 0;
    var downloadAttempts = 0;
    var installAttempts = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        switch (call.method) {
          case 'installedBuild':
            return installedBuild;
          case 'download':
            downloadAttempts++;
            expectSync(call.arguments, {
              'build': availableBuild,
              'size': 100,
              'hash': hash,
            });
            if (downloadAttempts == 1) {
              throw PlatformException(code: 'download', message: '下载失败，请重试。');
            }
            return null;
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
      // 真实应用入口须挂载检查器，并允许首次断网后返回前台重试。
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

      await tester.tap(find.text('下载并安装'));
      await tester.pumpAndSettle();
      expect(find.text('下载失败，请重试。'), findsOneWidget);
      await tester.tap(find.text('下载并安装'));
      await tester.pumpAndSettle();
      expect(find.textContaining('允许墨屿酒馆安装应用'), findsOneWidget);
      expect(find.text('继续安装'), findsOneWidget);

      await tester.tap(find.text('继续安装'));
      await tester.pumpAndSettle();
      expect(downloadAttempts, 2);
      expect(installAttempts, 2);
      expect(find.byType(AlertDialog), findsNothing);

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

      await tester.ensureVisible(find.text('游客免登录抢先体验'));
      await tester.tap(find.text('游客免登录抢先体验'));
      await tester.pumpAndSettle();
      final container =
          ProviderScope.containerOf(tester.element(find.byType(TavernApp)));
      container.read(appRouterProvider).go('/settings');
      await tester.pumpAndSettle();
      expect(find.text('检查应用更新'), findsOneWidget);
      offline = true;
      await tester.tap(find.text('检查应用更新'));
      await tester.pumpAndSettle();
      expect(find.text('暂时无法获取更新，请稍后重试。'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
        () => MockClient((request) async {
              if (request.url.host != 'api.github.com') {
                return http.Response('{}', 200);
              }
              expectSync(request.url.path,
                  '/repos/2032046053/moyu-tavern/releases/tags/latest');
              releaseRequests++;
              if (offline) return http.Response('{}', 503);
              return http.Response.bytes(
                  utf8.encode(jsonEncode({
                    ...release,
                    'name': '墨屿酒馆 (Build #$availableBuild)',
                  })),
                  200);
            }));
  });
}
