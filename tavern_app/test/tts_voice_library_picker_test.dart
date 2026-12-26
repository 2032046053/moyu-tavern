import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/audio/character_tts_service.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/chat/presentation/widgets/character_voice_sheet.dart';
import 'package:tavern_app/features/settings/presentation/model_hub_screen.dart';

void main() {
  testWidgets(
    'ModelHubScreen TTS Tab supports quick voice chips, full voice library modal, favorites, and saved model voice picker without overflow (mobile 360px)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // 预置 1 条已保存的 CosyVoice2 个人配音模型，验证已保存卡片「选音色」入口在 360px 下零溢出
      await container.read(characterVoiceProvider.notifier).batchSaveUserTtsModels(
        provider: 'openai',
        baseUrl: 'https://api.siliconflow.cn/v1',
        apiKey: 'sk-sf-local-test',
        models: const [
          TtsModelQueryOption(
            id: 'FunAudioLLM/CosyVoice2-0.5B',
            label: 'CosyVoice2 二次元中文',
            recommended: true,
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: const ModelHubScreen(initialTab: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 1. 检测到硅基流动渠道后，快捷音源条自动置顶 CosyVoice2 官方音色并支持一键点击选中
      final mainScrollable = find.byType(Scrollable).first;
      final annaChip = find.byKey(
        const Key('tts_quick_chip_FunAudioLLM/CosyVoice2-0.5B:anna'),
      );
      await tester.scrollUntilVisible(annaChip, 120, scrollable: mainScrollable);
      await tester.pumpAndSettle();
      await tester.tap(annaChip);
      await tester.pumpAndSettle();
      final voiceField = tester.widget<TextField>(
        find.byKey(const Key('tts_default_voice_field')),
      );
      expect(voiceField.controller?.text, 'FunAudioLLM/CosyVoice2-0.5B:anna');

      // 2. 点击「打开音源库」弹窗 -> 收藏并选取 Shimmer 音色
      final openLibBtn = find.byKey(const Key('tts_connect_open_voice_lib_btn'));
      await Scrollable.ensureVisible(
        tester.element(openLibBtn),
        alignment: 0.45,
      );
      await tester.pumpAndSettle();
      await tester.tap(openLibBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tts_voice_library_sheet')), findsOneWidget);

      await tester.enterText(find.byKey(const Key('tts_voice_lib_search')), '丝绒');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tts_voice_card_shimmer')), findsOneWidget);

      await tester.tap(find.byKey(const Key('tts_voice_fav_shimmer')));
      await tester.pumpAndSettle();
      expect(
        container
            .read(characterVoiceProvider)
            .favoriteVoices
            .any((f) => f.voiceId == 'shimmer'),
        isTrue,
      );

      await tester.tap(find.byKey(const Key('tts_voice_card_shimmer')));
      await tester.pumpAndSettle();
      expect(voiceField.controller?.text, 'shimmer');

      // 3. 在已保存配音模型卡片上点击「选音色」-> 自动展示 CosyVoice2 预置格式并更新模型默认音色
      final savedId = container.read(characterVoiceProvider).savedTtsModels.first.id;
      final pickSavedBtn = find.byKey(Key('tts_pick_voice_$savedId'));
      await tester.scrollUntilVisible(
        pickSavedBtn,
        200,
        scrollable: mainScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(pickSavedBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tts_voice_library_sheet')), findsOneWidget);

      final cosyAnna = find.byKey(
        const Key('tts_voice_card_FunAudioLLM/CosyVoice2-0.5B:anna'),
      );
      expect(cosyAnna, findsOneWidget);
      await tester.tap(cosyAnna);
      await tester.pumpAndSettle();

      final updatedModel = container
          .read(characterVoiceProvider)
          .savedTtsModels
          .firstWhere((m) => m.id == savedId);
      expect(updatedModel.defaultVoice, 'FunAudioLLM/CosyVoice2-0.5B:anna');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CharacterVoiceStudioSheet allows quick engine switch, voice library pick, and custom bookmark (desktop 1280px)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final firstChar = container.read(characterListProvider).first;

      await container.read(characterVoiceProvider.notifier).batchSaveUserTtsModels(
        provider: 'gemini',
        baseUrl: 'https://generativelanguage.googleapis.com',
        apiKey: 'AIza-test-key',
        models: const [
          TtsModelQueryOption(
            id: 'gemini-3.8-flash-tts',
            label: 'Gemini 3.8 Flash TTS',
            recommended: true,
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () => showCharacterVoiceStudioSheet(
                    context,
                    ref,
                    character: firstChar,
                  ),
                  child: const Text('打开配音工坊'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开配音工坊'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('character_voice_studio_sheet')), findsOneWidget);

      // 当前引擎为 Gemini，滚动到底部打开音源库并选取 Aoede
      final openBtn = find.byKey(const Key('char_voice_open_library_btn'));
      final listScrollable = find.descendant(
        of: find.byKey(const Key('character_voice_studio_sheet')),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        openBtn,
        220,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(openBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tts_voice_library_sheet')), findsOneWidget);
      final aoedeCard = find.byKey(const Key('tts_voice_card_Aoede'));
      expect(aoedeCard, findsOneWidget);
      await tester.tap(aoedeCard);
      await tester.pumpAndSettle();

      // 保存声线并验证角色自定义音色写入 Aoede
      await tester.tap(find.text('保存「${firstChar.name}」声线'));
      await tester.pumpAndSettle();

      final savedChar = container
          .read(characterListProvider)
          .firstWhere((c) => c.id == firstChar.id);
      expect(savedChar.effectiveVoiceConfig.customVoiceId, 'Aoede');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CharacterVoiceStudioSheet highlights custom external voice ID override and surfaces fallback notice banner (mobile 360px)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final baseChar = container.read(characterListProvider).first.copyWith(
            voiceConfig: const CharacterVoiceConfig(
              voicePresetId: 'sakura_genki',
              customVoiceId: 'voc_rn489h83rcvs',
            ),
          );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () => showCharacterVoiceStudioSheet(
                    context,
                    ref,
                    character: baseChar,
                  ),
                  child: const Text('打开角色声线'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开角色声线'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('voice_studio_custom_override_banner')),
        findsOneWidget,
      );
      expect(find.textContaining('voc_rn489h83rcvs'), findsWidgets);
      expect(find.text('试听自定义音色'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
