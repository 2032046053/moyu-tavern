import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/rich_rp_text.dart';

void main() {
  group('P0 BillingReceipt 安全账单与真实 Token 计数测试', () {
    test('缺失 cost/balanceAfter 时绝不输出 null 或 ¥null', () {
      final receipt = BillingReceipt.fromMap(const {
        'promptTokens': 1200,
        'cachedTokens': 800,
        'completionTokens': 350,
      });

      final summary = receipt.formatSummary();
      expect(summary, isNot(contains('null')));
      expect(summary, isNot(contains('¥null')));
      expect(summary, isNot(contains('·')));
      expect(summary, contains('输入 1200'));
      expect(summary, contains('缓存命中 800'));
      expect(summary, contains('输出 350 Token'));
      expect(receipt.resolvedTotalTokens, 1550);
    });

    test('完整账单正确格式化金额与总 Token', () {
      final receipt = BillingReceipt.fromMap(const {
        'cost': 0.001234,
        'balanceAfter': 18.5,
        'promptTokens': 2000,
        'cachedTokens': 1500,
        'completionTokens': 420,
        'totalTokens': 2420,
      });

      final summary = receipt.formatSummary();
      expect(summary, contains('扣费 ¥0.001234'));
      expect(summary, contains('余额 ¥18.5000'));
      expect(summary, contains('输入 2000 | 缓存命中 1500 | 输出 420 Token'));
      expect(receipt.resolvedTotalTokens, 2420);
    });
  });

  group('P0 RichRpText 流式增量安全切分测试', () {
    test('多段纯正文在最后一个双换行处拆出稳定前缀与活动尾部', () {
      const sample = '第一段场景描写。\n\n「第二段人物对话。」\n\n*第三段正在输出*';
      final split = RichRpText.splitStreamingPrefixForTest(sample);

      expect(split.stablePrefix, '第一段场景描写。\n\n「第二段人物对话。」');
      expect(split.activeTail, '*第三段正在输出*');
    });

    test('未闭合多段 <think> 或 <details> 绝不被拦腰截断', () {
      const unclosed =
          '稳定前文段落。\n\n<think>\n第一段推理\n\n第二段尚未闭合的推理\n\n第三段继续推理';
      final split = RichRpText.splitStreamingPrefixForTest(unclosed);

      expect(split.stablePrefix, '稳定前文段落。');
      expect(split.activeTail.startsWith('<think>'), isTrue);

      const unclosedFromStart = '<details><summary>状态</summary>\n\n属性1\n\n属性2';
      final splitStart = RichRpText.splitStreamingPrefixForTest(unclosedFromStart);
      expect(splitStart.stablePrefix, '');
      expect(splitStart.activeTail, unclosedFromStart);
    });

    testWidgets('流式与非流式 RichRpText 均可安全渲染', (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RichRpText(
                    text: '第一段。\n\n<think>推理完成</think>\n\n「你好」',
                    fontSize: 15,
                    lineHeight: 1.6,
                    isStreaming: true,
                  ),
                  RichRpText(
                    text: '第二段纯正文。\n\n「直接对话」',
                    fontSize: 15,
                    lineHeight: 1.6,
                    isStreaming: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('流式未闭合 <think> 立即渲染为收起态折叠卡且可点击展开',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: RichRpText(
                text: '前文正文。\n\n<think>正在逐字推演人物动机',
                fontSize: 15,
                lineHeight: 1.6,
                isStreaming: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('思维链 · 推理过程'), findsOneWidget);
      expect(find.text('生成中 · 展开'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('P0 ChatDraftStore 按角色隔离草稿持久化测试', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      ChatDraftStore.instance.resetForTest();
    });

    tearDown(() {
      ChatDraftStore.instance.resetForTest();
    });

    test('不同角色草稿互不串味且清空后立即消失', () async {
      ChatDraftStore.instance.writeDebounced('char_a', '给星野奏的未发草稿');
      ChatDraftStore.instance.writeDebounced('char_b', '给林晚的草稿');

      expect(await ChatDraftStore.instance.read('char_a'), '给星野奏的未发草稿');
      expect(await ChatDraftStore.instance.read('char_b'), '给林晚的草稿');

      await ChatDraftStore.instance.remove('char_a');
      expect(await ChatDraftStore.instance.read('char_a'), '');
      expect(await ChatDraftStore.instance.read('char_b'), '给林晚的草稿');
    });

    testWidgets('ChatInputBar 传入 draftKey 后自动恢复并在发送后清空草稿',
        (WidgetTester tester) async {
      ChatDraftStore.instance.flushImmediately('char_demo', '半句待发台词');
      var sent = '';

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatInputBar(
                draftKey: 'char_demo',
                isGenerating: false,
                accentColor: Colors.pinkAccent,
                blur: 8,
                onSend: (text) => sent = text,
                onSendVoice: (_, __) {},
                onStop: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text, '半句待发台词');

      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();

      expect(sent, '半句待发台词');
      expect(await ChatDraftStore.instance.read('char_demo'), '');
    });
  });
}
