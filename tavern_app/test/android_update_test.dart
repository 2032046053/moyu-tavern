import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/android_update.dart';

void main() {
  final hash = List.filled(64, 'a').join();
  final asset = {'name': 'moyu-tavern-latest.apk', 'size': 100, 'state': 'uploaded', 'digest': 'sha256:$hash'};
  final release = {'name': '墨屿酒馆 (Build #39)', 'tag_name': 'latest', 'draft': false,
    'prerelease': true, 'assets': [asset]};

  test('识别滚动发布的正式 APK 构建号与摘要', () {
    final apk = ApkRelease.parse(release);
    expect(apk.build, 39);
    expect(apk.size, 100);
    expect(apk.hash, hash);
  });

  test('忽略草稿和缺少有效摘要的发布', () {
    expect(() => ApkRelease.parse({...release, 'draft': true}), throwsFormatException);
    expect(() => ApkRelease.parse({...release, 'assets': [{...asset, 'digest': null}]}), throwsFormatException);
  });
}
