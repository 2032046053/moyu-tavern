import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_chronicle_and_gifts_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_delights_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/galgame_theater_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/stage_micro_fx.dart';
import 'package:tavern_app/features/image_gen/domain/image_gen_models.dart';
import 'package:tavern_app/shared/widgets/subscription_quota_pill.dart';

Widget _wrapTestApp({
  required Widget child,
  TavernThemePreset preset = TavernThemePreset.starlightOracle,
}) {
  return ProviderScope(
    child: MaterialApp(
      theme: buildTavernTheme(preset),
      home: Scaffold(body: child),
    ),
  );
}

CharacterCardModel _sampleCharacter() {
  return const CharacterCardModel(
    id: 'char_feiyu',
    name: '白露 绯羽',
    title: '九尾狐仙房客',
    tagline: '嘴硬心软的现代同居小狐仙',
    openingMessage: '「早上好，本尊今天也勉强准许你顺毛十分钟。」',
    lastActiveLabel: '刚刚',
    lastMessagePreview: '「早上好，本尊今天也勉强准许你顺毛十分钟。」',
    lorebookCount: 2,
    accentColor: Color(0xFFFB7299),
    themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
    tags: ['狐娘', '同居'],
    portraitAssetOrUrl: '',
  );
}

void main() {
  group('零遮挡 UI 回归与特色小功能验证', () {
    testWidgets(
      '1. 桌面立绘互动气泡严守 bubbleTopOffset=58，绝不遮挡顶部返回/换角色按钮',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(420, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapTestApp(
            child: SizedBox(
              width: 320,
              height: 540,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const PortraitPokeOverlay(
                    characterName: '白露 绯羽',
                    accentColor: Color(0xFFFB7299),
                    bubbleTopOffset: 58.0,
                    child: ColoredBox(color: Colors.black26),
                  ),
                  Positioned(
                    top: 12,
                    left: 12,
                    right: 12,
                    child: Container(
                      key: const Key('mock_portrait_top_bar'),
                      height: 36,
                      color: Colors.black45,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final detectorRect =
            tester.getRect(find.byKey(const Key('portrait_poke_detector')));
        await tester.tapAt(
          Offset(detectorRect.center.dx, detectorRect.top + 80),
        );
        await tester.pump();

        final topBarRect =
            tester.getRect(find.byKey(const Key('mock_portrait_top_bar')));
        final bubbleRect =
            tester.getRect(find.byKey(const Key('portrait_poke_speech_bubble')));
        expect(bubbleRect.top, greaterThanOrEqualTo(topBarRect.bottom + 4));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '2. Galgame 舞台 360px 窄屏：悬浮角色铭牌不遮挡分支选项、底部工具栏单行零折行、支持 CG 入口',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final msgs = <ChatMessage>[
          ChatMessage(
            id: 'm1',
            role: MessageRole.assistant,
            branches: const ['「今晚窗外落着细雨，不如把炉火拨旺一点吧。」'],
            createdAt: DateTime(2026, 12, 24, 21, 0),
            illustrations: const [
              MessageIllustrationItem(
                id: 'ill_1',
                url: '',
                prompt: 'cozy tavern rain night',
                size: '1024x1024',
                provider: 'openai_compat',
                model: 'gpt-image-1',
              ),
            ],
          ),
        ];

        await tester.pumpWidget(
          _wrapTestApp(
            child: GalgameTheaterStage(
              character: _sampleCharacter(),
              messages: msgs,
              isGenerating: false,
              onSelectChoice: (_) {},
              onSpeakLatest: (_) {},
              onCreatePolaroid: (_) {},
              onCreateQuotePoster: (_) {},
              onGenerateIllustration: (_) {},
              onRegenerate: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final thirdChoiceRect =
            tester.getRect(find.byKey(const Key('galgame_choice_btn_2')));
        final nameplateRect =
            tester.getRect(find.byKey(const Key('galgame_speaker_nameplate')));
        // 悬浮铭牌顶端必须在第 3 枚选项胶囊底端下方，杜绝 5px 遮挡重叠
        expect(nameplateRect.top, greaterThanOrEqualTo(thirdChoiceRect.bottom));

        // 底部快捷工具栏严格单行（<= 32px），绝不折行挤压台词文本
        final actionsBarRect =
            tester.getRect(find.byKey(const Key('galgame_mini_actions_bar')));
        expect(actionsBarRect.height, lessThanOrEqualTo(32.0));
        expect(find.text('CG(1)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '3. 好感里程碑贺卡支持手动一键收起 & 360px 窄屏彩蛋横幅零溢出 & 紧凑窗口额度胶囊避开顶栏',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        int affinity = 73;
        late StateSetter outerSetState;

        await tester.pumpWidget(
          _wrapTestApp(
            child: StatefulBuilder(
              builder: (ctx, setState) {
                outerSetState = setState;
                return Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      RealtimeEasterEggCard(
                        payload: const RealtimeEasterEggPayload(
                          occasion: 'birthday',
                          emoji: '🎂',
                          title: '生日快乐，旅人！',
                          message: '白露 绯羽 在酒馆壁炉边偷偷藏好了生日蛋糕与手写明信片，快去看看吧。',
                          actionLabel: '查收惊喜',
                          actionRoute: '/memories',
                          characterId: 'char_feiyu',
                          characterName: '白露 绯羽',
                          portraitUrl: '',
                          accentColor: Color(0xFFFB7299),
                        ),
                        onAction: () {},
                        onDismiss: () {},
                      ),
                      const SizedBox(height: 12),
                      AffectionDeltaOverlay(
                        characterId: 'char_feiyu',
                        characterName: '白露 绯羽',
                        affinity: affinity,
                        accentColor: const Color(0xFFFB7299),
                        onSnapMilestonePolaroid: () {},
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('realtime_easter_egg_card')), findsOneWidget);

        // 触发里程碑并通过关闭按钮立即收起
        outerSetState(() => affinity = 78);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('bond_milestone_card')), findsOneWidget);
        await tester.tap(find.byKey(const Key('bond_milestone_close_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('bond_milestone_card')), findsNothing);
        expect(tester.takeException(), isNull);

        // 紧凑桌面窗口 (<1200px) 下额度胶囊自动避开顶栏按钮区
        final compactQuotaOffset = QuotaPillPrefs.defaults.resolveOffset(
          viewport: const Size(1040, 700),
          pillSize: const Size(210, 28),
          isFullscreen: false,
          titleBarHeight: 40,
        );
        expect(compactQuotaOffset.dy, greaterThanOrEqualTo(96.0));
      },
    );

    test('4. 油腻套话雷达缓存命中且随新回复自动刷新', () {
      final now = DateTime(2026, 12, 24, 21, 0);
      final msgs = <ChatMessage>[
        ChatMessage(
          id: 'c1',
          role: MessageRole.assistant,
          branches: const ['她嘴角勾起，空气仿佛凝固。'],
          createdAt: now,
        ),
        ChatMessage(
          id: 'c2',
          role: MessageRole.assistant,
          branches: const ['她嘴角勾起，空气仿佛凝固。'],
          createdAt: now,
        ),
      ];
      final first = ClicheRadarAnalyzer.analyze(msgs);
      final second = ClicheRadarAnalyzer.analyze(msgs);
      expect(identical(first, second), isTrue);
      expect(first.first.count, 2);

      final extended = <ChatMessage>[
        ...msgs,
        ChatMessage(
          id: 'c3',
          role: MessageRole.assistant,
          branches: const ['她嘴角勾起，空气仿佛凝固。'],
          createdAt: now,
        ),
      ];
      final third = ClicheRadarAnalyzer.analyze(extended);
      expect(third.first.count, 3);
    });

    testWidgets(
      '5. 本场剧目场记本（好感曲线 + 场次跳转 + CG 画廊）与随身行囊赠礼抽屉全流程零溢出',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime(2026, 12, 24, 20, 0);
        final sessionMessages = <ChatMessage>[
          ChatMessage(
            id: 's1',
            role: MessageRole.assistant,
            branches: const ['*炉火噼啪作响* 「欢迎回到墨屿酒馆，今晚想喝点什么？」'],
            createdAt: now,
            statusData: const CharacterStatusData(
              timeText: '20:10 雨夜',
              location: '酒馆吧台',
              mood: '微醺惬意',
              affinity: 62,
              innerThought: '总算等到你了',
            ),
          ),
          ChatMessage(
            id: 's2',
            role: MessageRole.user,
            branches: const ['「来一杯桂花热红酒，顺便上楼看看夜景吧。」'],
            createdAt: now.add(const Duration(minutes: 2)),
          ),
          ChatMessage(
            id: 's3',
            role: MessageRole.assistant,
            branches: const ['「好呀，露台上的风刚好停了。」'],
            createdAt: now.add(const Duration(minutes: 4)),
            statusData: const CharacterStatusData(
              timeText: '20:30 晴夜',
              location: '二楼观星露台',
              mood: '心跳加速',
              affinity: 76,
              innerThought: '靠得好近',
            ),
            illustrations: const [
              MessageIllustrationItem(
                id: 'cg_1',
                url: '',
                prompt: 'balcony starlight',
                size: '1024x1024',
                provider: 'openai_compat',
                model: 'gpt-image-1',
              ),
            ],
          ),
        ];

        String? jumpedMessageId;
        String? filledGift;
        String? sentGift;

        await tester.pumpWidget(
          _wrapTestApp(
            child: Builder(
              builder: (ctx) => Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ElevatedButton(
                    onPressed: () => showSessionChronicleSheet(
                      ctx,
                      characterName: '白露 绯羽',
                      accentColor: const Color(0xFFFB7299),
                      messages: sessionMessages,
                      onJumpToMessage: (id) => jumpedMessageId = id,
                    ),
                    child: const Text('打开场记本'),
                  ),
                  ElevatedButton(
                    onPressed: () => showTavernGiftSheet(
                      ctx,
                      characterName: '白露 绯羽',
                      accentColor: const Color(0xFFFB7299),
                      onFillInput: (txt) => filledGift = txt,
                      onSendDirectly: (txt) => sentGift = txt,
                    ),
                    child: const Text('打开赠礼抽屉'),
                  ),
                ],
              ),
            ),
          ),
        );

        // 打开剧目场记本并验证好感曲线、场次时间线跳转与 CG 标签页
        await tester.tap(find.text('打开场记本'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('session_chronicle_sheet')), findsOneWidget);
        expect(find.byKey(const Key('chronicle_affinity_chart')), findsOneWidget);
        expect(find.text('酒馆吧台'), findsOneWidget);
        expect(find.text('二楼观星露台'), findsOneWidget);

        // 切到本场 CG 画廊
        await tester.tap(find.byKey(const Key('chronicle_tab_cg')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('chronicle_cg_cg_1')), findsOneWidget);

        // 切回场次时间线并点第 3 幕跳转
        await tester.tap(find.byKey(const Key('chronicle_tab_scenes')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('chronicle_scene_floor_3')),
        );
        await tester.tap(find.byKey(const Key('chronicle_scene_floor_3')));
        await tester.pumpAndSettle();
        expect(jumpedMessageId, 's3');

        // 打开随身行囊赠礼抽屉，测试自定义礼物 + 填入微调
        await tester.tap(find.text('打开赠礼抽屉'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('tavern_gift_sheet')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('gift_custom_input')),
          '一束蓝风铃',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('gift_fill_input_btn')));
        await tester.pumpAndSettle();
        expect(filledGift, contains('一束蓝风铃'));
        expect(filledGift, contains('白露 绯羽'));

        // 再次打开并点直接递给 TA
        await tester.tap(find.text('打开赠礼抽屉'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('gift_card_fried_tofu')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('gift_send_direct_btn')));
        await tester.pumpAndSettle();
        expect(sentGift, contains('炸油豆腐'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '6. 输入栏 / 斜杠指令速唤面板（过滤、执行、关闭）、快捷符号栏折叠持久化与外部草稿注入',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(400, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var chronicleOpened = false;
        var cgTriggered = false;
        final seedNotifier = ValueNotifier<String?>(null);
        addTearDown(seedNotifier.dispose);

        await tester.pumpWidget(
          _wrapTestApp(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                ChatInputBar(
                  isGenerating: false,
                  accentColor: const Color(0xFFFB7299),
                  blur: 8,
                  characterId: 'char_feiyu',
                  characterName: '白露 绯羽',
                  onOpenChronicle: () => chronicleOpened = true,
                  onTriggerLatestIllustration: () => cgTriggered = true,
                  externalInputSeed: seedNotifier,
                  onSend: (_) => true,
                  onSendVoice: (_, __) {},
                  onStop: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final textField = find.byType(TextField).last;

        // 输入 / 呼出斜杠指令面板
        await tester.enterText(textField, '/');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('chat_slash_command_panel')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('slash_cmd_gift')), findsOneWidget);
        expect(find.byKey(const Key('slash_cmd_recap')), findsOneWidget);
        expect(find.byKey(const Key('slash_cmd_cg')), findsOneWidget);

        // 输入 /re 实时筛选并触发 /recap
        await tester.enterText(textField, '/re');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('slash_cmd_recap')), findsOneWidget);
        expect(find.byKey(const Key('slash_cmd_gift')), findsNothing);
        await tester.tap(find.byKey(const Key('slash_cmd_recap')));
        await tester.pumpAndSettle();
        expect(chronicleOpened, isTrue);
        expect(
          find.byKey(const Key('chat_slash_command_panel')),
          findsNothing,
        );

        // 输入 /cg 触发插画绘制
        await tester.enterText(textField, '/cg');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('slash_cmd_cg')));
        await tester.pumpAndSettle();
        expect(cgTriggered, isTrue);

        // 输入 /ooc 插入 ((OOC: )) 模板
        await tester.enterText(textField, '/ooc');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('slash_cmd_ooc')));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(textField).controller?.text,
          '((OOC: ))',
        );

        // 外部赠礼文本注入到输入框
        seedNotifier.value = '*递过一杯温热抹茶拿铁*';
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(textField).controller?.text,
          '*递过一杯温热抹茶拿铁*',
        );

        // 折叠快捷符号栏并验证偏好落盘
        await tester.tap(
          find.byKey(const Key('chat_collapse_quick_symbols_btn')),
        );
        await tester.pumpAndSettle();
        final sp = await SharedPreferences.getInstance();
        expect(sp.getBool('moyu_chat_show_quick_symbols_v1'), isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
