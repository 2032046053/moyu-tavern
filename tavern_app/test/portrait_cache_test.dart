import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/portrait_cache.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/features/settings/presentation/media_cache_tile.dart';
import 'package:tavern_app/shared/widgets/tavern_portrait_image.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
  );
  var reads = 0;
  var cleared = false;
  var failClear = false;
  setUp(() {
    reads = 0;
    cleared = false;
    failClear = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PortraitCache.channel, (call) async {
      switch (call.method) {
        case 'imageBytes':
          reads++;
          expectSync(call.arguments['url'], contains('/uploads/'));
          return Uint8List.fromList(png);
        case 'info':
          return {'bytes': cleared ? 0 : 2097152, 'maxBytes': 536870912};
        case 'clear':
          if (failClear) throw PlatformException(code: 'disk');
          cleared = true;
          return null;
      }
      throw MissingPluginException();
    });
  });
  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PortraitCache.channel, null);
  });

  testWidgets('立绘与头像统一使用磁盘缓存并复用已解码图片', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    Future<void> showImage() async {
      await tester.pumpWidget(const MaterialApp(
          home: SizedBox(
        width: 100,
        height: 100,
        child: TavernPortraitImage(source: '/uploads/cache-test.png'),
      )));
      await tester.pumpAndSettle();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
    }

    await showImage();
    final image = tester.widget<Image>(find.byType(Image));
    expect(
        image.image,
        CachedPortraitImage(
            '${TavernApiClient.instance.baseUrl}/uploads/cache-test.png'));
    expect(reads, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await showImage();
    expect(reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('清理入口显示缓存大小并反馈操作结果', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: MediaCacheTile())));
    await tester.pumpAndSettle();
    expect(find.text('2.0 MiB · 上限 512 MiB'), findsOneWidget);
    failClear = true;
    await tester.tap(find.text('清理'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法清理媒体缓存，请稍后重试'), findsOneWidget);
    failClear = false;
    await tester.tap(find.text('清理'));
    await tester.pumpAndSettle();
    expect(cleared, isTrue);
    expect(find.text('0.0 MiB · 上限 512 MiB'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('其他平台保持原有网络图片加载方式', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(
        portraitNetworkImage('https://example.com/p.png'), isA<NetworkImage>());
  });
}
