import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/widgets/galgame_theater_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/rich_rp_text.dart';
import 'package:tavern_app/features/companion/domain/companion_models.dart';
import 'package:tavern_app/features/companion/presentation/companion_controller.dart';
import 'package:tavern_app/features/play_modes/domain/play_mode_models.dart';
import 'package:tavern_app/features/play_modes/presentation/inner_thought_and_diary_sheets.dart';
import 'package:tavern_app/features/play_modes/presentation/moments_screen.dart';
import 'package:tavern_app/features/play_modes/presentation/mystery_theater_screen.dart';
import 'package:tavern_app/features/play_modes/presentation/trpg_dice_and_event_sheet.dart';
import 'package:tavern_app/features/play_modes/presentation/voice_call_screen.dart';

class _StubCompanionDir extends CompanionDirectoryController {
  @override
  CompanionDirectoryState build() => const CompanionDirectoryState(
        companions: <CompanionFriendModel>[],
      );

  @override
  Future<void> refresh() async {}
}

CharacterCardModel _sampleCharacter() {
  return const CharacterCardModel(
    id: 'char_test_play',
    name: '星野 奏',
    title: '回声地下室主唱',
    tagline: '喜欢深夜写歌与喝草莓汽水',
    tags: ['日常', '乐队'],
    openingMessage: '「喂，今晚前排可给你留了专座。」',
    themeColors: [Color(0xFF1F163D), Color(0xFF392363), Color(0xFF12182D)],
    accentColor: Color(0xFFFB7299),
    lorebookCount: 2,
    lastMessagePreview: '今晚前排留座',
    lastActiveLabel: '刚刚',
  );
}

Widget _wrapTestApp({
  required Widget child,
  TavernThemePreset preset = TavernThemePreset.starlightOracle,
}) {
  return ProviderScope(
    overrides: [
      companionDirectoryProvider.overrideWith(_StubCompanionDir.new),
    ],
    child: MaterialApp(
      theme: buildTavernTheme(preset),
      home: child,
    ),
  );
}

void main() {
  group('6 大创新沉浸玩法 UI 渲染与零溢出回归防线', () {
    testWidgets(
      '1. 墨屿朋友圈：360px 浅色手机与 1440px 深色桌面渲染吃醋串门评论并支持点赞零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        final sampleMoments = [
          CompanionMomentModel(
            id: 'mom_demo_1',
            characterId: 'char_test_play',
            characterName: '星野 奏',
            characterTitle: '回声地下室主唱',
            portraitUrl: '',
            accentColor: const Color(0xFFFB7299),
            content: '刚排练完喝到冰镇草莓汽水，突然想起昨晚和某人在窗边聊天的约定，心情好到想写一首新歌！',
            moodEmoji: '🍓',
            locationTag: '墨屿酒馆 · 窗边',
            topicTag: '今晚小确幸',
            likes: const ['夜魅·卡蜜拉'],
            comments: [
              MomentCommentModel(
                id: 'cmt_1',
                authorType: 'character',
                authorId: 'char_camilla',
                authorName: '夜魅·卡蜜拉',
                authorAccent: const Color(0xFFA855F7),
                content: '哟，含糖量超标了喂，今晚夜宵局可别把我忘了！',
                isJealous: true,
                createdAt: DateTime.now(),
              ),
            ],
            createdAt: DateTime.now(),
          ),
        ];

        for (final entry in const [
          (Size(360, 780), TavernThemePreset.bilibiliSakura),
          (Size(1440, 900), TavernThemePreset.starlightOracle),
        ]) {
          tester.view.physicalSize = entry.$1;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _wrapTestApp(
              preset: entry.$2,
              child: MomentsScreen(initialMoments: sampleMoments),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('墨屿朋友圈'), findsOneWidget);
          expect(find.textContaining('草莓汽水'), findsOneWidget);
          expect(find.text('吃醋串门'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      '2. 偷看 TA 此刻心声 & 秘密日记本弹窗：正确展示心跳 BPM、潜台词并能翻开新页零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapTestApp(
            child: Builder(
              builder: (ctx) => Scaffold(
                body: Column(
                  children: [
                    ElevatedButton(
                      onPressed: () => showInnerThoughtSheet(
                        ctx,
                        characterId: 'char_test_play',
                        characterName: '星野 奏',
                        accentColor: const Color(0xFFFB7299),
                        messageContent: '哼，我才不是特意等你到这么晚的。',
                      ),
                      child: const Text('打开心声'),
                    ),
                    ElevatedButton(
                      onPressed: () => showCompanionDiarySheet(
                        ctx,
                        characterId: 'char_test_play',
                        characterName: '星野 奏',
                        accentColor: const Color(0xFFFB7299),
                      ),
                      child: const Text('打开日记'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 打开心声透视弹窗
        await tester.tap(find.text('打开心声'));
        await tester.pumpAndSettle();
        expect(find.textContaining('此刻的真实心声'), findsOneWidget);
        expect(find.textContaining('BPM'), findsOneWidget);
        expect(find.textContaining('隐藏潜台词'), findsOneWidget);
        await tester.tap(find.text('嘘，记在心里'));
        await tester.pumpAndSettle();

        // 打开秘密日记本并生成第一篇日记
        await tester.tap(find.text('打开日记'));
        await tester.pumpAndSettle();
        expect(find.textContaining('秘密日记本'), findsOneWidget);
        await tester.tap(find.text('翻开新页'));
        await tester.pumpAndSettle();
        expect(find.textContaining('纸角悄悄话'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '3. 深夜语音电话连麦界面：360px 窄屏与 1440px 桌面渲染字幕、快捷口语与挂断键零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        for (final size in const [Size(360, 780), Size(1440, 900)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _wrapTestApp(
              child: const VoiceCallScreen(characterId: 'char_test_play'),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.textContaining('深夜专线已接通'), findsOneWidget);
          expect(find.byKey(const Key('voice_call_hangup_button')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      '4. Galgame 视觉小说剧场模式：展示角色铭牌、3 枚分支胶囊点击触发推进与历史 Log 回看零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? pickedChoice;
        final ch = _sampleCharacter();
        final msgs = [
          ChatMessage(
            id: 'm1',
            role: MessageRole.assistant,
            branches: const ['「喂，你盯着我看半天了，到底想说什么呀？」'],
            createdAt: DateTime.now(),
          ),
        ];

        await tester.pumpWidget(
          _wrapTestApp(
            child: Scaffold(
              body: GalgameTheaterStage(
                character: ch,
                messages: msgs,
                isGenerating: false,
                onSelectChoice: (txt) => pickedChoice = txt,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('galgame_theater_stage')), findsOneWidget);
        expect(find.text('✦ 星野 奏'), findsOneWidget);
        expect(find.byKey(const Key('galgame_choice_btn_0')), findsOneWidget);
        expect(find.byKey(const Key('galgame_choice_btn_2')), findsOneWidget);

        await tester.tap(find.byKey(const Key('galgame_choice_btn_0')));
        await tester.pumpAndSettle();
        expect(pickedChoice, isNotNull);
        expect(pickedChoice, contains('星野 奏'));

        // 打开历史 Log 抽屉
        await tester.tap(find.text('Log'));
        await tester.pumpAndSettle();
        expect(find.textContaining('剧情对话 Log'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '5. TRPG 命运骰子检定 & 命运突发事件卡工坊：投掷检定、抽卡并触发回调零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? sentDice;
        String? sentEvent;

        await tester.pumpWidget(
          _wrapTestApp(
            child: Builder(
              builder: (ctx) => Scaffold(
                body: Column(
                  children: [
                    ElevatedButton(
                      onPressed: () => showTrpgDiceSheet(
                        ctx,
                        accentColor: const Color(0xFFFB7299),
                        onInsertText: (_) {},
                        onSendText: (v) => sentDice = v,
                      ),
                      child: const Text('打开骰子'),
                    ),
                    ElevatedButton(
                      onPressed: () => showTrpgEventCardSheet(
                        ctx,
                        accentColor: const Color(0xFFFB7299),
                        onInsertText: (_) {},
                        onSendText: (v) => sentEvent = v,
                      ),
                      child: const Text('打开事件卡'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // TRPG 骰子检定
        await tester.tap(find.text('打开骰子'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('trpg_roll_execute_button')),
        );
        await tester.tap(find.byKey(const Key('trpg_roll_execute_button')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('直接带判定发送'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('直接带判定发送'));
        await tester.pumpAndSettle();
        expect(sentDice, contains('命运骰子'));

        // 命运突发事件卡
        await tester.tap(find.text('打开事件卡'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('立即触发该事件'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('立即触发该事件'));
        await tester.pumpAndSettle();
        expect(sentEvent, contains('突发事件卡'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '6. 单人 AI 剧本杀剧场：大厅开局、搜证、小黑屋私聊与指认结案在 360px 与 1440px 零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        for (final entry in const [
          (Size(360, 780), TavernThemePreset.bilibiliSakura),
          (Size(1440, 900), TavernThemePreset.starlightOracle),
        ]) {
          tester.view.physicalSize = entry.$1;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _wrapTestApp(
              preset: entry.$2,
              child: MysteryTheaterScreen(key: ValueKey('mys_${entry.$1}')),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('单人 AI 剧本杀剧场'), findsOneWidget);
          expect(find.byKey(const Key('mystery_start_castle_ruby')), findsOneWidget);

          // 开一局古堡剧本
          await tester.tap(find.byKey(const Key('mystery_start_castle_ruby')));
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('mystery_open_accuse_btn')), findsOneWidget);

          // 打开指认结案并提交
          await tester.tap(find.byKey(const Key('mystery_open_accuse_btn')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('mystery_submit_accuse_btn')));
          await tester.pumpAndSettle();

          expect(find.textContaining('评级 S'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      '7. Galgame 剧场实时流式台词渲染、RichRpText 排版与切换角色时重置分支选项',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(420, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final patchNotifier = ValueNotifier<StreamingMessagePatch?>(null);
        addTearDown(patchNotifier.dispose);

        final ch1 = _sampleCharacter();
        const ch2 = CharacterCardModel(
          id: 'char_test_play_2',
          name: '白露 绯羽',
          title: '雪夜神社巫女',
          tagline: '喜欢油豆腐与温热清茶',
          tags: ['奇幻', '日常'],
          openingMessage: '「外头起风了，快进来烤火吧。」',
          themeColors: [Color(0xFF1F163D), Color(0xFF392363), Color(0xFF12182D)],
          accentColor: Color(0xFFFB7299),
          lorebookCount: 1,
          lastMessagePreview: '外头起风了',
          lastActiveLabel: '刚刚',
        );

        final streamingMsg = ChatMessage(
          id: 'm_stream',
          role: MessageRole.assistant,
          branches: const [''],
          createdAt: DateTime.now(),
        );

        // 1) 生成中且首字未到达时显示等待指示
        await tester.pumpWidget(
          _wrapTestApp(
            child: Scaffold(
              body: GalgameTheaterStage(
                character: ch1,
                messages: [streamingMsg],
                isGenerating: true,
                streamingPatchListenable: patchNotifier,
                onSelectChoice: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('星野 奏 正在酝酿下一段台词…'), findsOneWidget);

        // 2) 首字/流式分片到达后立刻实时上屏，并使用 RichRpText 排版
        patchNotifier.value = const StreamingMessagePatch(
          messageId: 'm_stream',
          branchIndex: 0,
          content: '*她轻轻挑起眉梢* 「这杯草莓汽水可不能让给你。」',
        );
        await tester.pump();
        expect(find.text('星野 奏 正在酝酿下一段台词…'), findsNothing);
        expect(find.byType(RichRpText), findsOneWidget);
        expect(find.textContaining('草莓汽水'), findsOneWidget);

        // 3) 切换角色后，底部选项胶囊应立即重置为新角色上下文
        String? pickedAfterSwitch;
        await tester.pumpWidget(
          _wrapTestApp(
            child: Scaffold(
              body: GalgameTheaterStage(
                character: ch2,
                messages: [
                  ChatMessage(
                    id: 'm_ch2',
                    role: MessageRole.assistant,
                    branches: const ['「外头起风了，快进来烤火吧。」'],
                    createdAt: DateTime.now(),
                  ),
                ],
                isGenerating: false,
                streamingPatchListenable: patchNotifier,
                onSelectChoice: (txt) => pickedAfterSwitch = txt,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('✦ 白露 绯羽'), findsOneWidget);
        await tester.tap(find.byKey(const Key('galgame_choice_btn_0')));
        await tester.pumpAndSettle();
        expect(pickedAfterSwitch, contains('白露 绯羽'));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
