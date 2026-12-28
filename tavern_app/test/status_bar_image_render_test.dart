import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/presentation/widgets/rich_rp_text.dart';

/// 合法 1x1 粉色 PNG 的标准 Base64（离线测试可真实解码出像素，无外部网络依赖）
const String _kValid1x1PngDataUri =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  test('RichRpText.extractInlineImages 无损保留 <img>、反转义 &amp; 并过滤危险协议', () {
    const html = '''
<center>
  <img src="https://cdn.discordapp.com/attachments/1/2/anis.png?ex=1&amp;is=2" alt="阿尼斯">
</center>
<img src="javascript:alert(1)">
<img src="data:image/svg+xml;base64,PHN2Zz4=">
『2134/08/15/下午』 『14:35』 『周四』 『阿尼斯』
🤖种族：妮姬
''';
    final res = RichRpText.extractInlineImages(html);
    expect(res.images.length, 1);
    expect(
      res.images.first.url,
      'https://cdn.discordapp.com/attachments/1/2/anis.png?ex=1&is=2',
    );
    expect(res.images.first.alt, '阿尼斯');
    expect(res.text, contains('🤖种族：妮姬'));
    expect(res.text.contains('javascript:'), isFalse);
  });

  for (final entry in <(String, Size, Key)>[
    ('桌面宽屏图文并排', const Size(1280, 820), const Key('rp_fold_side_by_side_layout')),
    ('手机窄屏上下排布', const Size(360, 740), const Key('rp_fold_stacked_layout')),
  ]) {
    testWidgets(
      '妮姬 <StatusBlock>+<details>+<center><img> 在${entry.$1}下无损渲染立绘且无残留标签、零溢出',
      (tester) async {
        tester.view.physicalSize = entry.$2;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        const sample = '''
阿尼斯对着拉毗吐了吐舌头。

<StatusBlock>
<details><summary>---阿尼斯状态栏---</summary>
<center><img src="$_kValid1x1PngDataUri" alt="阿尼斯立绘"></center>
『2134/08/15/下午』 『14:35』 『周四』 『阿尼斯』 『前哨基地指挥中心』
🤖种族：妮姬
⏰外表年龄：17岁左右的火爆辣妹
💋对指挥官的好感值：85
</details>
</StatusBlock>
''';

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: const RichRpText(
                  text: sample,
                  fontSize: 15,
                  lineHeight: 1.6,
                  isStreaming: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 绝不泄露原始 <StatusBlock> 或 <center> 标签
        expect(find.textContaining('<StatusBlock>'), findsNothing);
        expect(find.textContaining('<center>'), findsNothing);
        expect(find.text('---阿尼斯状态栏---'), findsOneWidget);
        expect(find.byKey(const Key('rp_fold_has_image_badge')), findsOneWidget);

        // 点击展开状态栏 -> 验证对应视口的图文布局与真实 Image 组件渲染
        await tester.tap(find.text('---阿尼斯状态栏---'));
        await tester.pumpAndSettle();

        expect(find.byKey(entry.$3), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
        expect(find.textContaining('🤖种族：妮姬'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('正文内联 ![alt](url) 与 <img> 图片也能正常渲染且零溢出', (tester) async {
    tester.view.physicalSize = const Size(420, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    const proseWithImg = '''
她推开指挥室的门，手里提着一袋冰镇汽水。

![阿尼斯微笑]($_kValid1x1PngDataUri)

「指挥官，今天天气这么热，先喝一口吧！」
''';

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.starlightOracle),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: const RichRpText(
              text: proseWithImg,
              fontSize: 15,
              lineHeight: 1.6,
              isStreaming: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('阿尼斯微笑'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
