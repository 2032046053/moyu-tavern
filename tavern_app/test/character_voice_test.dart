import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/audio/character_tts_service.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/chat/presentation/widgets/character_voice_sheet.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';

void main() {
  group('角色情感语音演绎与声线工坊端到端 UI 测试', () {
    test('角色名片自动推断贴脸声线原型与配置序列化正确', () {
      expect(
        VoicePresetOption.inferPresetId(name: '夜魅·卡蜜拉', title: '暗夜怪盗女王'),
        'velvet_queen',
      );
      expect(
        VoicePresetOption.inferPresetId(name: '裴玄衣', title: '古风病弱美人世子'),
        'ancient_noble_male',
      );
      expect(
        VoicePresetOption.inferPresetId(name: '陆星辞', title: '反差纯情傲娇同桌'),
        'sweet_tsundere',
      );
      expect(
        VoicePresetOption.inferPresetId(name: '星野 奏', title: '草莓汽水主唱'),
        'sakura_genki',
      );

      final cfg = CharacterVoiceConfig.fromJson(const {
        'voicePresetId': 'deep_duke_male',
        'actingStyle': '低沉优雅、带着护短宠溺感',
        'readMode': 'full_story',
        'speed': 1.15,
      });
      expect(cfg.voicePresetId, 'deep_duke_male');
      expect(cfg.readMode, VoiceReadMode.fullStory);
      expect(cfg.speed, closeTo(1.15, 0.001));
    });

    testWidgets('桌面端聊天室展示消息情感演绎胶囊与声线工坊居中琉璃窗，可切换声线/自动朗读并保存',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final firstChar = container.read(characterListProvider).first;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.moonlitCathedral),
            home: ChatScreen(characterId: firstChar.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 1. 首句 AI 剧情开场白附带「演绎台词」情感演播胶囊
      expect(find.byType(CharacterVoicePlayPill), findsAtLeastNWidgets(1));
      expect(find.text('演绎台词'), findsAtLeastNWidgets(1));

      // 2. 左翼立绘台底部与右翼控制台均提供配音声线入口
      final studioBtn = find.byKey(const Key('desktop_wing_voice_studio_btn'));
      expect(studioBtn, findsOneWidget);
      expect(find.byKey(const Key('drawer_character_voice_card')), findsOneWidget);

      // 3. 点击打开「角色情感配音工坊」居中琉璃弹窗
      await tester.tap(studioBtn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('character_voice_studio_sheet')), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('剧情写完后自动朗读台词（Galgame 配音模式）'), findsOneWidget);

      // 4. 开启自动朗读开关、选择「魅惑御姐女王」声线并保存
      await tester.tap(find.text('剧情写完后自动朗读台词（Galgame 配音模式）'));
      await tester.pumpAndSettle();
      expect(container.read(characterVoiceProvider).autoSpeakReplies, isTrue);

      await tester.tap(find.text('魅惑御姐女王'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存「${firstChar.name}」声线'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 验证角色本地声线配置已即时更新
      final updated = container
          .read(characterListProvider)
          .firstWhere((c) => c.id == firstChar.id);
      expect(updated.effectiveVoiceConfig.voicePresetId, 'velvet_queen');
    });

    testWidgets('手机端聊天室与外观设置页完整展示情感配音演播胶囊与语音引擎卡片且零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final firstChar = container.read(characterListProvider).first;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: ChatScreen(characterId: firstChar.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(CharacterVoicePlayPill), findsAtLeastNWidgets(1));

      // 外观设置页包含角色情感配音 (TTS) 配置卡片
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const AppSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('角色情感配音 (TTS) 与朗读偏好'), findsOneWidget);
    });
  });
}
