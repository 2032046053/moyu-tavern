import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/platform/local_subscription_types.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/domain/chat_novel_exporter.dart';
import 'package:tavern_app/features/chat/presentation/widgets/galgame_theater_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/chat/presentation/widgets/preset_choice_card.dart';

Widget _wrapApp(
  Widget child, {
  TavernThemePreset preset = TavernThemePreset.starlightOracle,
}) {
  return ProviderScope(
    child: MaterialApp(
      theme: buildTavernTheme(preset),
      home: Scaffold(body: child),
    ),
  );
}

CharacterCardModel _sampleChar() {
  return const CharacterCardModel(
    id: 'char_xiaoci',
    name: '星野 奏',
    title: '地下拍卖场包厢侍者',
    tagline: '沉静优雅的暗夜旅伴',
    openingMessage: '「欢迎光临二层西侧贵宾包厢。」',
    lastActiveLabel: '刚刚',
    lastMessagePreview: '「欢迎光临二层西侧贵宾包厢。」',
    lorebookCount: 1,
    accentColor: Color(0xFFFB7299),
    themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
    tags: ['剧情'],
    portraitAssetOrUrl: '',
  );
}

const String _sampleXiaociReply = '''
舞台中央的拍卖师微微欠身，包厢内威士忌与木质香薰的气息交织。

<details><summary>ARCHIVE LOG / 记录</summary>
PG.1
地点：地下拍卖场二层西侧贵宾包厢
</details>

<moyu_choices>{"title":"小此为你准备了几个选项哦~","items":[{"emoji":"😳","text":"按下茶几上的银色呼叫铃，告诉拍卖师这件藏品我用双倍价格直接买断。"},{"emoji":"🚀","text":"拿起桌上的黄铜竞拍牌，平静地报出三十五枚硬币的价格，正式加入竞拍。"},{"emoji":"💬","text":"暂时不急着举牌，继续靠在真皮扶手椅上喝完剩下的威士忌。"},{"emoji":"😈","text":"按响呼叫铃让包厢侍者进来，慢慢端详并等待竞拍结束。"}]}</moyu_choices>
''';

void main() {
  group('预设自带互动选项卡（PresetChoiceCard）端到端测试', () {
    test('1. PresetChoiceParser 解析标准 <moyu_choices>、原始选项标签、折叠选项与流式未闭合隐藏', () {
      // 标准协议块
      final res = PresetChoiceParser.extract(_sampleXiaociReply);
      expect(res.blocks, hasLength(1));
      expect(res.blocks.first.title, '小此为你准备了几个选项哦~');
      expect(res.blocks.first.items, hasLength(4));
      expect(res.blocks.first.items[0].emoji, '😳');
      expect(res.blocks.first.items[1].emoji, '🚀');
      expect(res.cleanText, contains('舞台中央的拍卖师微微欠身'));
      expect(res.cleanText, isNot(contains('moyu_choices')));

      // 无正则兜底：原始 <剧情选项> 标签
      const rawCn = '''
她望向窗外的细雨。
<剧情选项>
1. 🌸 牵住她微凉的指尖
2. ⚡ 追问昨晚消失的真相
</剧情选项>
''';
      final cnRes = PresetChoiceParser.extract(rawCn);
      expect(cnRes.blocks, hasLength(1));
      expect(cnRes.blocks.first.title, '剧情选项');
      expect(cnRes.blocks.first.items.map((e) => e.emoji).toList(), ['🌸', '⚡']);
      expect(cnRes.blocks.first.items.first.text, '牵住她微凉的指尖');

      // 历史消息被旧正则转成 <details><summary>小此为你准备了几个选项哦~</summary> 的自动升级
      const legacyDetails = '''
正文内容。
<details><summary>小此为你准备了几个选项哦~</summary>
😳 直接买断
🚀 举牌竞拍
</details>
''';
      final detRes = PresetChoiceParser.extract(legacyDetails);
      expect(detRes.blocks, hasLength(1));
      expect(detRes.blocks.first.title, '小此为你准备了几个选项哦~');
      expect(detRes.blocks.first.items, hasLength(2));

      // 流式阶段未闭合 <options> 应隐藏不闪现
      const streamingRaw = '她抬眼看着你。\n<options>\n😳 走上前去';
      final streamRes =
          PresetChoiceParser.extract(streamingRaw, isStreaming: true);
      expect(streamRes.hasPendingChoiceBlock, isTrue);
      expect(streamRes.cleanText, '她抬眼看着你。');
    });

    testWidgets(
      '2. 沉浸与气泡模式在 360px 窄屏与 1280px 桌面均零溢出渲染选项卡，并支持点击发送与填入输入框微调',
      (WidgetTester tester) async {
        final sentChoices = <String>[];
        final filledChoices = <String>[];

        final msg = ChatMessage(
          id: 'msg_ai_1',
          role: MessageRole.assistant,
          branches: const [_sampleXiaociReply],
          activeBranchIndex: 0,
          createdAt: DateTime(2026, 12, 25),
        );

        for (final size in const [Size(360, 780), Size(1280, 820)]) {
          for (final mode in const [ReadingMode.immersive, ReadingMode.bubble]) {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              _wrapApp(
                SingleChildScrollView(
                  child: ChatMessageItem(
                    message: msg,
                    characterName: '星野 奏',
                    accentColor: const Color(0xFFFB7299),
                    isLatestAssistant: true,
                    prefs: UiPreferences(readingMode: mode),
                    onSwipeBranch: (_) {},
                    onRegenerate: () {},
                    onEdit: (_) {},
                    onDelete: () {},
                    onSelectPresetChoice: sentChoices.add,
                    onFillPresetChoice: filledChoices.add,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(find.byKey(const Key('preset_choice_card')), findsOneWidget);
            expect(find.text('小此为你准备了几个选项哦~'), findsOneWidget);
            expect(find.byKey(const Key('preset_choice_item_0')), findsOneWidget);
            expect(find.byKey(const Key('preset_choice_item_3')), findsOneWidget);
            expect(find.textContaining('moyu_choices'), findsNothing);
          }
        }

        // 点击第 2 个选项直接发送
        await tester.ensureVisible(find.byKey(const Key('preset_choice_item_1')));
        await tester.tap(find.byKey(const Key('preset_choice_item_1')));
        await tester.pump();
        expect(sentChoices, isNotEmpty);
        expect(sentChoices.last, contains('三十五枚硬币'));

        // 点击第 1 个选项右侧「填入输入框微调」图标
        final fillFinder = find.byIcon(Icons.edit_note_rounded).first;
        await tester.ensureVisible(fillFinder);
        await tester.tap(fillFinder);
        await tester.pump();
        expect(filledChoices, isNotEmpty);
        expect(filledChoices.last, contains('双倍价格直接买断'));
      },
    );

    testWidgets(
      '3. 非最新历史楼层的选项卡默认自动折叠，避免长历史列表刷屏',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(420, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final oldMsg = ChatMessage(
          id: 'msg_old_1',
          role: MessageRole.assistant,
          branches: const [_sampleXiaociReply],
          activeBranchIndex: 0,
          createdAt: DateTime(2026, 12, 25),
        );

        await tester.pumpWidget(
          _wrapApp(
            SingleChildScrollView(
              child: ChatMessageItem(
                message: oldMsg,
                characterName: '星野 奏',
                accentColor: const Color(0xFFFB7299),
                isLatestAssistant: false,
                prefs: const UiPreferences(readingMode: ReadingMode.immersive),
                onSwipeBranch: (_) {},
                onRegenerate: () {},
                onEdit: (_) {},
                onDelete: () {},
                onSelectPresetChoice: (_) {},
                onFillPresetChoice: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('小此为你准备了几个选项哦~'), findsOneWidget);
        expect(find.text('4 项'), findsOneWidget);
        // 历史楼层默认折叠，选项条目不可见
        expect(find.byKey(const Key('preset_choice_item_0')), findsNothing);
      },
    );

    testWidgets(
      '4. Galgame 剧场模式自动接管预设自带选项并展示预设标题',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(900, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? picked;
        final msg = ChatMessage(
          id: 'msg_gal_1',
          role: MessageRole.assistant,
          branches: const [_sampleXiaociReply],
          activeBranchIndex: 0,
          createdAt: DateTime(2026, 12, 25),
        );

        await tester.pumpWidget(
          _wrapApp(
            GalgameTheaterStage(
              character: _sampleChar(),
              messages: [msg],
              isGenerating: false,
              onSelectChoice: (v) => picked = v,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('小此为你准备了几个选项哦~'), findsOneWidget);
        expect(find.byKey(const Key('galgame_choice_btn_0')), findsOneWidget);
        await tester.tap(find.byKey(const Key('galgame_choice_btn_1')));
        await tester.pump();
        expect(picked, contains('三十五枚硬币'));
      },
    );

    test('5. 轻小说导出与本地订阅流式清洗自动剥离选项卡协议块', () {
      final exported = ChatNovelExporter.cleanMessageText(_sampleXiaociReply);
      expect(exported, contains('舞台中央的拍卖师微微欠身'));
      expect(exported, isNot(contains('moyu_choices')));
      expect(exported, isNot(contains('双倍价格直接买断')));

      final partial = stripPartialLocalStatusForDisplay(
        '她微微一笑。\n<options>\n😳 第一项正在流式生成',
      );
      expect(partial, '她微微一笑。');
    });
  });
}
