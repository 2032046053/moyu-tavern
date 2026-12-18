import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/android_update.dart';
import 'package:tavern_app/core/platform/windows_installer_io.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/core/windows_update.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';

/// 真实模拟服务端发送 HTTP 响应头 + 部分字节后 TCP 突然断流
Future<void> _sendPartialThenAbort(
  HttpRequest req, {
  required int statusCode,
  required int totalLength,
  required int rangeStart,
  required List<int> bodyChunk,
}) async {
  req.response.statusCode = statusCode;
  req.response.headers.set(
    HttpHeaders.contentLengthHeader,
    totalLength - rangeStart,
  );
  if (statusCode == HttpStatus.partialContent) {
    req.response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $rangeStart-${totalLength - 1}/$totalLength',
    );
  }
  final socket = await req.response.detachSocket(writeHeaders: true);
  socket.add(bodyChunk);
  await socket.flush();
  socket.destroy();
}

void main() {
  group('更新包断点续传核心引擎（真实本地 HTTP Range 服务器回归）', () {
    late Directory tempDir;
    late List<int> payload;
    late String payloadSha256;
    HttpOverrides? prevHttpOverrides;

    setUp(() async {
      prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('moyu_resume_test_');
      payload = List<int>.generate(256 * 1024, (i) => (i * 31 + 17) & 0xFF);
      payloadSha256 = sha256.convert(payload).toString();
    });

    tearDown(() async {
      HttpOverrides.global = prevHttpOverrides;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('传输中途连续 2 次断流：自动携带 Range 断点续传，0 字节重复下载且通过 SHA-256 校验', () async {
      var reqCount = 0;
      final seenRanges = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((req) async {
        reqCount++;
        final range = req.headers.value(HttpHeaders.rangeHeader);
        seenRanges.add(range);

        final start = (range != null && range.startsWith('bytes='))
            ? int.parse(range.substring(6).split('-').first)
            : 0;
        final isPartial = range != null;

        if (reqCount == 1) {
          // 第 1 次只发前 80KB 后强行掐断连接
          await _sendPartialThenAbort(
            req,
            statusCode: HttpStatus.ok,
            totalLength: payload.length,
            rangeStart: 0,
            bodyChunk: payload.sublist(0, 80 * 1024),
          );
          return;
        }
        if (reqCount == 2) {
          // 第 2 次从断点续发 90KB 后再次掐断连接
          await _sendPartialThenAbort(
            req,
            statusCode: HttpStatus.partialContent,
            totalLength: payload.length,
            rangeStart: start,
            bodyChunk: payload.sublist(start, start + 90 * 1024),
          );
          return;
        }
        // 第 3 次补发剩余全部字节
        req.response.statusCode =
            isPartial ? HttpStatus.partialContent : HttpStatus.ok;
        if (isPartial) {
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${payload.length - 1}/${payload.length}',
          );
        }
        req.response.headers
            .set(HttpHeaders.contentLengthHeader, payload.length - start);
        req.response.add(payload.sublist(start));
        await req.response.close();
      });

      final target = File('${tempDir.path}${Platform.pathSeparator}setup.exe');
      final retryLogs = <int>[];
      final outcome = await downloadFileWithResume(
        urls: ['http://127.0.0.1:${server.port}/pkg.exe'],
        targetFile: target,
        expectedSize: payload.length,
        expectedSha256: payloadSha256,
        retryDelays: const [Duration(milliseconds: 10), Duration(milliseconds: 10)],
        onProgress: (_, __, ___) {},
        onRetry: (attempt, _, downloaded, __) => retryLogs.add(downloaded),
      );

      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      expect(outcome.savedPath, target.path);
      expect(await target.exists(), isTrue);
      expect(await File('${target.path}.part').exists(), isFalse);
      expect(await target.readAsBytes(), equals(payload));
      expect(
        seenRanges,
        equals([null, 'bytes=${80 * 1024}-', 'bytes=${170 * 1024}-']),
      );
      expect(retryLogs, equals([80 * 1024, 170 * 1024]));
    });

    test('彻底断网失败后完整保留 .part 分片，用户恢复网络后点击继续下载直接从断点续传', () async {
      var failAfterFirstChunk = true;
      final seenRanges = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        seenRanges.add(range);
        if (failAfterFirstChunk && range != null) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await req.response.close();
          return;
        }
        if (failAfterFirstChunk) {
          await _sendPartialThenAbort(
            req,
            statusCode: HttpStatus.ok,
            totalLength: payload.length,
            rangeStart: 0,
            bodyChunk: payload.sublist(0, 100 * 1024),
          );
          return;
        }
        final start = (range != null && range.startsWith('bytes='))
            ? int.parse(range.substring(6).split('-').first)
            : 0;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${payload.length - 1}/${payload.length}',
        );
        req.response.headers
            .set(HttpHeaders.contentLengthHeader, payload.length - start);
        req.response.add(payload.sublist(start));
        await req.response.close();
      });

      final target = File('${tempDir.path}${Platform.pathSeparator}setup2.exe');
      final part = File('${target.path}.part');

      // 第一次调用：收完 100KB 后服务端持续 503，应返回 resumable=true 且绝不删 .part
      final first = await downloadFileWithResume(
        urls: ['http://127.0.0.1:${server.port}/pkg.exe'],
        targetFile: target,
        expectedSize: payload.length,
        expectedSha256: payloadSha256,
        retryDelays: const [Duration(milliseconds: 5)],
        onProgress: (_, __, ___) {},
      );
      expect(first.isSuccess, isFalse);
      expect(first.resumable, isTrue);
      expect(first.downloadedBytes, 100 * 1024);
      expect(await part.exists(), isTrue);
      expect(await part.length(), 100 * 1024);

      // 网络恢复，用户点击「继续下载」：从 100KB 精准续传剩余 156KB
      failAfterFirstChunk = false;
      final resumed = await downloadFileWithResume(
        urls: ['http://127.0.0.1:${server.port}/pkg.exe'],
        targetFile: target,
        expectedSize: payload.length,
        expectedSha256: payloadSha256,
        retryDelays: const [Duration(milliseconds: 5)],
        onProgress: (_, __, ___) {},
      );
      expect(resumed.isSuccess, isTrue, reason: resumed.errorMessage);
      expect(await target.readAsBytes(), equals(payload));
      expect(seenRanges.last, 'bytes=${100 * 1024}-');
    });

    test('主下载源中断后自动带着同一份 .part 切换备用镜像源接力续传', () async {
      final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final mirror = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(primary.close);
      addTearDown(mirror.close);

      var primaryHits = 0;
      primary.listen((req) async {
        primaryHits++;
        if (primaryHits == 1) {
          await _sendPartialThenAbort(
            req,
            statusCode: HttpStatus.ok,
            totalLength: payload.length,
            rangeStart: 0,
            bodyChunk: payload.sublist(0, 64 * 1024),
          );
          return;
        }
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      });

      String? mirrorRangeHeader;
      mirror.listen((req) async {
        mirrorRangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        final start = int.parse(mirrorRangeHeader!.substring(6).split('-').first);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${payload.length - 1}/${payload.length}',
        );
        req.response.headers
            .set(HttpHeaders.contentLengthHeader, payload.length - start);
        req.response.add(payload.sublist(start));
        await req.response.close();
      });

      final target = File('${tempDir.path}${Platform.pathSeparator}setup3.exe');
      final outcome = await downloadFileWithResume(
        urls: [
          'http://127.0.0.1:${primary.port}/primary.exe',
          'http://127.0.0.1:${mirror.port}/mirror.exe',
        ],
        targetFile: target,
        expectedSize: payload.length,
        expectedSha256: payloadSha256,
        retryDelays: const [Duration(milliseconds: 5)],
        onProgress: (_, __, ___) {},
      );

      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      expect(mirrorRangeHeader, 'bytes=${64 * 1024}-');
      expect(await target.readAsBytes(), equals(payload));
    });

    test('对端忽略 Range 返回全量 200 OK 以及本地损坏分片均能自动安全纠偏并通过 SHA-256', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((req) async {
        // 故意忽略 Range，总是返回 200 全量包
        req.response.statusCode = HttpStatus.ok;
        req.response.headers
            .set(HttpHeaders.contentLengthHeader, payload.length);
        req.response.add(payload);
        await req.response.close();
      });

      // 场景 A：已有部分分片，对端忽略 Range 返回 200 -> 应截断重头写，绝不拼错
      final targetA = File('${tempDir.path}${Platform.pathSeparator}setupA.exe');
      await File('${targetA.path}.part').writeAsBytes(payload.sublist(0, 50 * 1024));
      final outA = await downloadFileWithResume(
        urls: ['http://127.0.0.1:${server.port}/pkg.exe'],
        targetFile: targetA,
        expectedSize: payload.length,
        expectedSha256: payloadSha256,
        retryDelays: const [Duration(milliseconds: 5)],
        onProgress: (_, __, ___) {},
      );
      expect(outA.isSuccess, isTrue);
      expect(await targetA.readAsBytes(), equals(payload));

      // 场景 B：本地已有长度相同但内容损坏的 .part -> SHA-256 检出损坏自动删掉并重下成功
      final targetB = File('${tempDir.path}${Platform.pathSeparator}setupB.exe');
      final corrupted = List<int>.filled(payload.length, 0xAA);
      await File('${targetB.path}.part').writeAsBytes(corrupted);
      final outB = await downloadFileWithResume(
        urls: ['http://127.0.0.1:${server.port}/pkg.exe'],
        targetFile: targetB,
        expectedSize: payload.length,
        expectedSha256: payloadSha256,
        retryDelays: const [Duration(milliseconds: 5)],
        onProgress: (_, __, ___) {},
      );
      expect(outB.isSuccess, isTrue);
      expect(await targetB.readAsBytes(), equals(payload));
    });
  });

  group('安卓与桌面端设置页断点续传状态展示与一键继续下载', () {
    testWidgets('安卓端下载中断保留进度并展示「继续下载」，点击直接从断点续传不归零', (tester) async {
      SharedPreferences.setMockInitialValues({});
      debugResetAndroidUpdateState();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        debugResetAndroidUpdateState();
      });

      const channel = MethodChannel('icu.moyubooks.tavern/update');
      var starts = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          switch (call.method) {
            case 'startBackgroundDownload':
              starts++;
              return true;
            case 'getPartialBytes':
              return 20 * 1024 * 1024;
            default:
              return null;
          }
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));

      final hash = List.filled(64, 'b').join();
      final rel = ApkRelease(95, 50 * 1024 * 1024, hash);
      apkUpdateProgress.value = ApkUpdateProgress(
        stage: ApkUpdateStage.failed,
        release: rel,
        installedBuild: 94,
        downloadedBytes: 20 * 1024 * 1024,
        totalBytes: 50 * 1024 * 1024,
        resumable: true,
        errorMessage: '传输中断（已保存 20.0 MB / 50.0 MB），点击「继续下载」可从断点续传。',
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            navigatorKey: updateNavigatorKey,
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const AppSettingsScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('更新已暂停 · Build #95'), findsOneWidget);
      expect(find.text('继续下载'), findsOneWidget);

      await tester.tap(find.text('继续下载'));
      await tester.pump();
      expect(starts, 1);
      // 验证点「继续下载」后进度直接从 20MB 起步，绝不归零
      expect(apkUpdateProgress.value.stage, ApkUpdateStage.downloading);
      expect(apkUpdateProgress.value.downloadedBytes, 20 * 1024 * 1024);
    });

    test('WindowsUpdateProgress 覆盖 retrying 与 failed 断点保留态的进度比例与文案', () {
      const hash =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final rel = WindowsReleaseInfo(
        build: 96,
        installerSize: 40 * 1024 * 1024,
        installerSha256: hash,
        installerUrl: '/api/app/windows/releases/96/$hash.exe',
      );

      final retrying = WindowsUpdateProgress(
        stage: WindowsUpdateStage.retrying,
        release: rel,
        downloadedBytes: 20 * 1024 * 1024,
        totalBytes: 40 * 1024 * 1024,
        retryAttempt: 2,
        maxRetries: 4,
        resumable: true,
      );
      expect(retrying.isBusy, isTrue);
      expect(retrying.fraction, closeTo(0.5, 0.01));
      expect(retrying.summary, contains('自动断点续传 (2/4)'));

      final paused = WindowsUpdateProgress(
        stage: WindowsUpdateStage.failed,
        release: rel,
        downloadedBytes: 20 * 1024 * 1024,
        totalBytes: 40 * 1024 * 1024,
        resumable: true,
      );
      expect(paused.isBusy, isFalse);
      expect(paused.fraction, closeTo(0.5, 0.01));
      expect(paused.summary, contains('已保存 20.0 MB / 40.0 MB'));
    });
  });
}
