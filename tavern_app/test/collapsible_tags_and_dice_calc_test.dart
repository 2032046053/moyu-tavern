import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_novel_exporter.dart';
import 'package:tavern_app/features/chat/presentation/widgets/rich_rp_text.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_controller.dart';

void main() {
  group('RichRpText 扩展折叠块识别（<dice_calculation> 与复合预设标签）', () {
    test('精准识别骰子检定/变量/复合思维链标签且绝不误折正文或标准 HTML 标签', () {
      expect(RichRpText.isCollapsibleTagName('dice_calculation'), isTrue);
      expect(RichRpText.isCollapsibleTagName('UpdateVariable'), isTrue);
      expect(RichRpText.isCollapsibleTagName('konatan_planning~'), isTrue);
      expect(RichRpText.isCollapsibleTagName('combat_roll_check'), isTrue);
      expect(RichRpText.isCollapsibleTagName('tucao'), isTrue);
      expect(RichRpText.isCollapsibleTagName('剧情推演'), isTrue);

      // 正文包裹与标准 HTML 标签不得误折
      expect(RichRpText.isCollapsibleTagName('story'), isFalse);
      expect(RichRpText.isCollapsibleTagName('now_plot'), isFalse);
      expect(RichRpText.isCollapsibleTagName('content'), isFalse);
      expect(RichRpText.isCollapsibleTagName('正文'), isFalse);
      expect(RichRpText.isCollapsibleTagName('dialog'), isFalse);
      expect(RichRpText.isCollapsibleTagName('strong'), isFalse);
      expect(RichRpText.isCollapsibleTagName('moyu_choices'), isFalse);
    });

    test('流式切分遇到含空行的未闭合 <dice_calculation> 不会提前切进稳定前缀', () {
      const streaming = '前半段正文。\n\n'
          '<dice_calculation>\n'
          '本轮虚拟推演检定。\n\n'
          '获取外部熵：145656\n\n'
          '更新种子：974723624';
      final split = RichRpText.splitStreamingPrefixForTest(streaming);
      expect(split.stablePrefix, '前半段正文。');
      expect(split.activeTail.startsWith('<dice_calculation>'), isTrue);
    });

    testWidgets(
      '历史与流式消息中的 <dice_calculation> 和 <UpdateVariable> 默认折叠为卡片，点击可展开查看',
      (WidgetTester tester) async {
        const sample = '她说完直起腰，目光平静地注视着窗外。\n'
            '<dice_calculation>\n'
            '本轮虚拟推演检定：定力检定。\n\n'
            '获取外部熵：时间戳后六位是145656。\n'
            '获取d100结果：(974723624%100)+1=25。\n'
            '</dice_calculation>\n'
            '<UpdateVariable>\n'
            '当前种子 = 974723624\n'
            '</UpdateVariable>\n'
            '<think>角色此时需要保持镇定。</think>\n'
            '“一切都还来得及。”';

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const Scaffold(
                body: SingleChildScrollView(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: RichRpText(
                      text: sample,
                      fontSize: 15.5,
                      lineHeight: 1.7,
                      isStreaming: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 默认折叠：正文可见，裸标签与内部算式均不在正文中，且 3 张折叠卡均处于收起态 (showFirst)
        expect(find.textContaining('她说完直起腰'), findsOneWidget);
        expect(find.textContaining('一切都还来得及'), findsOneWidget);
        expect(find.textContaining('<dice_calculation>'), findsNothing);
        expect(find.text('检定 / 推演计算'), findsOneWidget);
        expect(find.text('状态 / 变量记录'), findsOneWidget);
        expect(find.text('思维链 · 推理过程'), findsOneWidget);

        final proseTexts = tester
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
            .join('\n');
        expect(proseTexts, isNot(contains('获取外部熵')));
        expect(proseTexts, isNot(contains('当前种子 = 974723624')));

        final fadesBefore = tester
            .widgetList<AnimatedCrossFade>(find.byType(AnimatedCrossFade))
            .toList();
        expect(fadesBefore.length, 3);
        expect(
          fadesBefore.every((f) => f.crossFadeState == CrossFadeState.showFirst),
          isTrue,
        );

        // 点击「检定 / 推演计算」后第一张折叠卡展开为 showSecond
        await tester.tap(find.text('检定 / 推演计算'));
        await tester.pumpAndSettle();
        final fadesAfter = tester
            .widgetList<AnimatedCrossFade>(find.byType(AnimatedCrossFade))
            .toList();
        expect(fadesAfter.first.crossFadeState, CrossFadeState.showSecond);
        expect(find.textContaining('获取外部熵：时间戳后六位是145656'), findsOneWidget);
      },
    );

    testWidgets('被截断未闭合的 <dice_calculation> 同样收进折叠卡绝不裸露正文',
        (WidgetTester tester) async {
      const truncated = '灯火微摇。\n<dice_calculation>\n获取外部熵：145656\n更新种子：974723624';

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: RichRpText(
                  text: truncated,
                  fontSize: 15.5,
                  lineHeight: 1.7,
                  isStreaming: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('灯火微摇'), findsOneWidget);
      expect(find.text('检定 / 推演计算'), findsOneWidget);
      final proseTexts = tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
          .join('\n');
      expect(proseTexts, isNot(contains('获取外部熵')));
      final fade = tester.widget<AnimatedCrossFade>(
        find.byType(AnimatedCrossFade),
      );
      expect(fade.crossFadeState, CrossFadeState.showFirst);
    });

    test('生图写词与轻小说导出均彻底清洗 <dice_calculation> 数值块', () {
      const sample =
          '夜风吹动窗帘。\n<dice_calculation>\n获取外部熵：145656\n</dice_calculation>\n她回过头来。';
      final forImg = sanitizeSceneTextForImagePrompt(sample);
      expect(forImg, contains('夜风吹动窗帘'));
      expect(forImg, contains('她回过头来'));
      expect(forImg, isNot(contains('dice_calculation')));
      expect(forImg, isNot(contains('145656')));

      final forNovel = ChatNovelExporter.cleanMessageText(sample);
      expect(forNovel, contains('夜风吹动窗帘'));
      expect(forNovel, contains('她回过头来'));
      expect(forNovel, isNot(contains('145656')));
    });
  });
}
