import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/audio/ambient_sound_service.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_delights_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_rp_tools_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/stage_micro_fx.dart';
import 'package:tavern_app/shared/widgets/theme_ambient_effects.dart';

Widget _wrapApp({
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

void main() {
  group('墨屿酒馆 10 项趣味小巧思全栈回归防线', () {
    test('1. 场景氛围自动识别与离线算法白噪音 WAV 合成', () {
      final rain = SceneAmbientDetector.detect(
        latestText: '窗外暴雨倾盆，雨滴拍打在酒馆玻璃上。',
      );
      expect(rain, isNotNull);
      expect(rain!.effectType, ThemeAmbientEffectType.nightRain);
      expect(rain.recommendedTrack, AmbientSoundTrack.rain);

      final snow = SceneAmbientDetector.detect(
        status: const CharacterStatusData(
          timeText: '冬夜 · 飘雪',
          location: '雪山木屋',
          mood: '安静',
          affinity: 70,
          innerThought: '',
        ),
      );
      expect(snow?.effectType, ThemeAmbientEffectType.snowfall);

      for (final track in const [
        AmbientSoundTrack.rain,
        AmbientSoundTrack.fireplace,
        AmbientSoundTrack.ocean,
        AmbientSoundTrack.nightBreeze,
      ]) {
        final wav = AmbientSoundController.synthesizeAmbientWav(track);
        expect(wav.length, greaterThan(44));
        expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
        expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      }
    });

    test('2. 油腻套话雷达精准捕获高频内置套话与自定义复读短语', () {
      final now = DateTime.now();
      final msgs = List<ChatMessage>.generate(
        5,
        (i) => ChatMessage(
          id: 'm_$i',
          role: MessageRole.assistant,
          branches: const [
            '她嘴角勾起一抹不易察觉的弧度，空气仿佛凝固，轻轻擦拭着怀表表盖。',
          ],
          createdAt: now,
        ),
      );
      final hits = ClicheRadarAnalyzer.analyze(msgs);
      final phrases = hits.map((h) => h.phrase).toList();
      expect(phrases, contains('嘴角勾起'));
      expect(phrases, contains('不易察觉的弧度'));
      expect(phrases, contains('空气仿佛凝固'));
      expect(hits.first.count, greaterThanOrEqualTo(5));
    });

    testWidgets(
      '3. 输入栏秘密纸条、油腻词雷达弹窗、破冰钩子与名场面金句卡片零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(400, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String whisper = '';
        List<String> banned = <String>[];
        String? filledFromSpark;
        final sampleMessages = [
          ChatMessage(
            id: 'a1',
            role: MessageRole.assistant,
            branches: const ['她嘴角勾起，空气仿佛凝固。'],
            createdAt: DateTime.now(),
          ),
          ChatMessage(
            id: 'a2',
            role: MessageRole.assistant,
            branches: const ['她嘴角勾起，空气仿佛凝固。'],
            createdAt: DateTime.now(),
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            child: Builder(
              builder: (ctx) => Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ElevatedButton(
                        onPressed: () => showQuotePosterSheet(
                          ctx,
                          characterName: '星野 奏',
                          characterTitle: '回声地下室主唱',
                          quoteText: '「今晚的星光，只留给坐在前排的你。」',
                          accentColor: const Color(0xFFFB7299),
                        ),
                        child: const Text('打开金句卡'),
                      ),
                    ],
                  ),
                  ChatInputBar(
                    isGenerating: false,
                    accentColor: const Color(0xFFFB7299),
                    blur: 8,
                    characterId: 'char_1',
                    characterName: '星野 奏',
                    directorWhisper: whisper,
                    onDirectorWhisperChanged: (v) => whisper = v,
                    bannedPhraseCount: banned.length,
                    clicheWarningCount: 2,
                    onOpenClicheRadar: () => showClicheRadarSheet(
                      ctx,
                      characterName: '星野 奏',
                      accentColor: const Color(0xFFFB7299),
                      messages: sampleMessages,
                      activeBannedPhrases: banned,
                      onUpdateBannedPhrases: (next) => banned = next,
                    ),
                    onOpenAmbientStage: () => showAmbientStageSheet(
                      ctx,
                      accentColor: const Color(0xFFFB7299),
                    ),
                    onSend: (txt) {
                      filledFromSpark = txt;
                      return true;
                    },
                    onSendVoice: (_, __) {},
                    onStop: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 打开秘密纸条并输入暗指令
        await tester.ensureVisible(
          find.byKey(const Key('chat_quick_whisper_chip')),
        );
        await tester.tap(find.byKey(const Key('chat_quick_whisper_chip')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('director_whisper_strip')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('director_whisper_input')),
          '下一轮突然停电',
        );
        expect(whisper, '下一轮突然停电');

        // 打开油腻词雷达并添加自定义禁词
        await tester.ensureVisible(
          find.byKey(const Key('chat_quick_cliche_chip')),
        );
        await tester.tap(find.byKey(const Key('chat_quick_cliche_chip')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('cliche_radar_sheet')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('cliche_custom_input')),
          '微不可察地挑眉',
        );
        await tester.tap(find.byKey(const Key('cliche_add_custom_btn')));
        await tester.pumpAndSettle();
        expect(banned, contains('微不可察地挑眉'));
        Navigator.of(tester.element(find.byKey(const Key('cliche_radar_sheet'))))
            .pop();
        await tester.pumpAndSettle();

        // 打开破冰剧情钩子并触发发送
        await tester.ensureVisible(
          find.byKey(const Key('chat_quick_plot_spark_chip')),
        );
        await tester.tap(find.byKey(const Key('chat_quick_plot_spark_chip')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plot_spark_sheet')), findsOneWidget);
        await tester.ensureVisible(find.text('直接抛出').first);
        await tester.tap(find.text('直接抛出').first);
        await tester.pumpAndSettle();
        expect(filledFromSpark, isNotNull);

        // 打开名场面金句卡片并切换主题风格
        await tester.tap(find.text('打开金句卡'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('quote_poster_sheet')), findsOneWidget);
        await tester.tap(find.text('🌸 樱落信笺'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('quote_poster_export_btn')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '4. 立绘摸摸头彩蛋、好感跳动 +♥ 与羁绊里程碑贺卡、生日/凌晨彩蛋及书签升级',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(420, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? pokedZone;
        int affinity = 73;
        late StateSetter outerSetState;

        await tester.pumpWidget(
          _wrapApp(
            child: StatefulBuilder(
              builder: (ctx, setState) {
                outerSetState = setState;
                return Column(
                  children: [
                    RealtimeEasterEggSlot(
                      fallbackCharacterId: 'char_1',
                      fallbackCharacterName: '白露 绯羽',
                      nowOverride: DateTime(2026, 8, 15, 10, 0),
                      birthdayOverride: '08-15',
                    ),
                    AffectionDeltaOverlay(
                      characterId: 'char_1',
                      characterName: '白露 绯羽',
                      affinity: affinity,
                      accentColor: const Color(0xFFFB7299),
                    ),
                    SizedBox(
                      width: 260,
                      height: 300,
                      child: PortraitPokeOverlay(
                        characterName: '白露 绯羽',
                        accentColor: const Color(0xFFFB7299),
                        onPokeBonus: (zone) => pokedZone = zone,
                        child: const ColoredBox(color: Colors.black26),
                      ),
                    ),
                    ElevatedButton(
                      onPressed: () => showChatBookmarksDialog(
                        context: ctx,
                        characterId: 'char_1',
                        characterName: '白露 绯羽',
                        userName: '旅人',
                        messages: [
                          ChatMessage(
                            id: 'bm_1',
                            role: MessageRole.assistant,
                            branches: const ['「今晚的月色真美。」'],
                            createdAt: DateTime.now(),
                          ),
                        ],
                        bookmarkedIds: const {'bm_1'},
                        onJumpToMessage: (_) {},
                        onRemoveBookmark: (_) {},
                        onForkFromBookmark: (_, __) {},
                      ),
                      child: const Text('打开书签'),
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) 生日彩蛋横幅渲染
        expect(find.byKey(const Key('realtime_easter_egg_card')), findsOneWidget);
        expect(find.textContaining('生日快乐'), findsOneWidget);

        // 2) 摸摸头互动触发气泡
        final detectorRect =
            tester.getRect(find.byKey(const Key('portrait_poke_detector')));
        await tester.tapAt(
          Offset(detectorRect.center.dx, detectorRect.top + 40),
        );
        await tester.pump();
        expect(pokedZone, 'head');
        expect(
          find.byKey(const Key('portrait_poke_speech_bubble')),
          findsOneWidget,
        );

        // 3) 好感度 73 -> 77：弹出 +4 ♥ 飘字并解锁 75 里程碑「心动暧昧」
        outerSetState(() => affinity = 77);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('affection_delta_badge')), findsOneWidget);
        expect(find.textContaining('+4'), findsOneWidget);
        expect(find.byKey(const Key('bond_milestone_card')), findsOneWidget);
        expect(find.textContaining('心动暧昧'), findsOneWidget);

        // 4) 剧情书签升级弹窗（含命名与分叉世界线入口）
        await tester.tap(find.text('打开书签'));
        await tester.pumpAndSettle();
        expect(find.textContaining('剧情书签与传送门'), findsOneWidget);
        expect(find.byTooltip('命名此书签'), findsOneWidget);
        expect(find.byTooltip('从此书签开启新世界线'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
