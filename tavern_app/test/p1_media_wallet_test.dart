import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/shared/widgets/tavern_portrait_image.dart';

void main() {
  group('P1 Base64 Data-URI 字节预算 LRU 缓存测试', () {
    setUp(() {
      clearDecodedDataUriCacheForTest();
    });

    tearDown(() {
      clearDecodedDataUriCacheForTest();
    });

    String makeDataUri(int byteLen, int fillByte) {
      final raw = List<int>.filled(byteLen, fillByte);
      return 'data:image/png;base64,${base64Encode(raw)}';
    }

    test('正常解码并累加字节缓存，命中缓存不重复增长字节计数', () {
      final uri = makeDataUri(1024, 1);
      final first = decodeDataUriForTest(uri);
      expect(first, isNotNull);
      expect(first!.length, 1024);
      expect(decodedDataUriCacheBytesForTest(), 1024);
      expect(decodedDataUriCacheCountForTest(), 1);

      final second = decodeDataUriForTest(uri);
      expect(second, isNotNull);
      expect(decodedDataUriCacheBytesForTest(), 1024);
      expect(decodedDataUriCacheCountForTest(), 1);
    });

    test('单图超过 8MB 时拒绝缓存与解码', () {
      final huge = makeDataUri(8 * 1024 * 1024 + 64, 7);
      final decoded = decodeDataUriForTest(huge);
      expect(decoded, isNull);
      expect(decodedDataUriCacheBytesForTest(), 0);
      expect(decodedDataUriCacheCountForTest(), 0);
    });

    test('总字节数超过 48MB 预算时自动按 LRU 淘汰最旧条目', () {
      // 写入 8 张 7MB 图（总计 56MB > 48MB 预算），最终缓存总字节数必须收敛在 48MB 内
      for (var i = 0; i < 8; i++) {
        final uri = makeDataUri(7 * 1024 * 1024, i + 1);
        final decoded = decodeDataUriForTest(uri);
        expect(decoded, isNotNull);
      }
      expect(
        decodedDataUriCacheBytesForTest(),
        lessThanOrEqualTo(48 * 1024 * 1024),
      );
      expect(decodedDataUriCacheCountForTest(), lessThanOrEqualTo(6));
    });
  });

  group('P1 PortraitVideoQuota 全局网格视频并发配额测试', () {
    setUp(() {
      PortraitVideoQuota.instance.resetForTest(maxConcurrent: 1);
    });

    tearDown(() {
      PortraitVideoQuota.instance.resetForTest(maxConcurrent: 1);
    });

    test('默认单路并发配额严格互斥且 release 不会下溢', () {
      expect(PortraitVideoQuota.instance.activeCount, 0);
      expect(PortraitVideoQuota.instance.acquire(), isTrue);
      expect(PortraitVideoQuota.instance.activeCount, 1);
      expect(PortraitVideoQuota.instance.acquire(), isFalse);

      PortraitVideoQuota.instance.release();
      expect(PortraitVideoQuota.instance.activeCount, 0);
      PortraitVideoQuota.instance.release();
      expect(PortraitVideoQuota.instance.activeCount, 0);

      expect(PortraitVideoQuota.instance.acquire(), isTrue);
      expect(PortraitVideoQuota.instance.activeCount, 1);
    });
  });
}
