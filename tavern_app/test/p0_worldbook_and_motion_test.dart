import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/motion/tavern_motion_policy.dart';
import 'package:tavern_app/features/worldbook/domain/worldbook_package.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_controller.dart';

void main() {
  group('P0-5 世界书发布字段完整性 & P0-6 系统减少动效策略', () {
    setUp(() {
      TavernMotionPolicy.resetForTest();
    });

    test('buildPublishPayload 完整保留 secondaryKeywords/selectiveLogic/order/enabled',
        () {
      const book = WorldbookPackageModel(
        id: 'wb_test',
        title: '高阶世界书',
        author: '测试馆长',
        summary: '校验全字段不丢失',
        coverAsset: '',
        accentColor: Color(0xFFFB7299),
        tags: ['测试'],
        downloadsCount: 1,
        entries: [
          WorldbookEntryModel(
            id: 'e1',
            title: '血月誓言',
            keywords: '血月, 誓言',
            secondaryKeywords: '钟楼, 午夜',
            selectiveLogic: 2,
            content: '钟楼午夜钟声响起时触发隐藏誓约。',
            isConstant: false,
            order: 35,
            enabled: false,
          ),
        ],
      );

      final payload = WorldbookLibraryNotifier.buildPublishPayload(book);
      final entries = payload['entries'] as List<dynamic>;
      expect(entries, hasLength(1));
      final entry = entries.first as Map<String, dynamic>;
      expect(entry['secondaryKeywords'], '钟楼, 午夜');
      expect(entry['selectiveLogic'], 2);
      expect(entry['order'], 35);
      expect(entry['enabled'], false);
      expect(entry['isConstant'], false);
    });

    testWidgets('MediaQuery.disableAnimations 为 true 时统一停用立绘与影院动效',
        (WidgetTester tester) async {
      bool? reduced;
      bool? animatePortrait;
      bool? animateFx;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (context) {
                reduced = TavernMotionPolicy.reduceMotion(context);
                animatePortrait =
                    TavernMotionPolicy.shouldAnimatePortrait(context);
                animateFx = TavernMotionPolicy.shouldAnimateCinemaFx(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(reduced, isTrue);
      expect(animatePortrait, isFalse);
      expect(animateFx, isFalse);
    });

    testWidgets('应用内手动开启低动效模式时立即降级动效', (WidgetTester tester) async {
      TavernMotionPolicy.userReduceMotion.value = true;
      bool? animatePortrait;
      bool? animateFx;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (context) {
                animatePortrait =
                    TavernMotionPolicy.shouldAnimatePortrait(context);
                animateFx = TavernMotionPolicy.shouldAnimateCinemaFx(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(animatePortrait, isFalse);
      expect(animateFx, isFalse);
    });
  });
}
