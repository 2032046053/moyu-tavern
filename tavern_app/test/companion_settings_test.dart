import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_controller.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/chat/presentation/widgets/cinematic_reveal_widgets.dart';
import 'package:tavern_app/features/companion/presentation/companion_chat_screen.dart';
import 'package:tavern_app/features/companion/presentation/companion_controller.dart';
import 'package:tavern_app/features/companion/presentation/companion_model_tile.dart';
import 'package:tavern_app/features/companion/presentation/companion_preferences.dart';

class _TestAuth extends AuthController {
  @override
  AuthState build() => const AuthState();

  void switchAccount(String uid) {
    state = AuthState(
      user: TavernUser(id: uid, email: '', nickname: uid, userPersona: ''),
    );
  }
}

void main() {
  testWidgets('伴侣模型接入只写专用接口，保存后刷新显示', (tester) async {
    final saved = <String, dynamic>{'channel': 'follow', 'modelId': ''};
    final client = MockClient((request) async {
      expect(request.url.path, '/api/companion-model');
      if (request.method == 'PUT') {
        saved.addAll(jsonDecode(request.body) as Map<String, dynamic>);
      }
      return http.Response(
          jsonEncode({
            'channel': saved['channel'],
            'modelId': saved['modelId'],
            'baseUrl': saved['baseUrl'] ?? '',
            'saved': [
              {'id': 'mine', 'label': 'M1', 'model': 'M1', 'baseUrl': ''}
            ],
            'global': [],
            'official': [],
          }),
          200);
    });
    await http.runWithClient(() async {
      final api = TavernApiClient.instance;
      api.configure(baseUrl: 'https://test.invalid', accessToken: 'test');
      addTearDown(api.clearLocalPlan);
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(ProviderScope(
        overrides: [authControllerProvider.overrideWith(_TestAuth.new)],
        child: const MaterialApp(home: Scaffold(body: CompanionModelTile())),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('模型接入'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('跟随酒馆模型').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('个人 · M1').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved, {'channel': 'saved', 'modelId': 'mine'});
      expect(find.text('个人 · M1'), findsOneWidget);
      await tester.tap(find.text('模型接入'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('个人 · M1').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('伴侣专用接口').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请填写接口地址、模型名称和 API Key'), findsOneWidget);
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'https://model.invalid/v1');
      await tester.enterText(fields.at(1), 'private');
      expect(tester.widget<TextField>(fields.at(2)).obscureText, isTrue);
      await tester.enterText(fields.at(2), 'fixture-only');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved['channel'], 'custom');
      expect(saved['modelId'], 'private');
      expect(find.text('伴侣专用 · private'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, () => client);
  });

  test('伴侣外观按账号持久化，切换账号后恢复各自配置', () async {
    SharedPreferences.setMockInitialValues({});
    final auth = _TestAuth();
    final container = ProviderContainer(overrides: [
      authControllerProvider.overrideWith(() => auth),
    ]);
    addTearDown(container.dispose);
    container.read(authControllerProvider);
    auth.switchAccount('A');
    final prefs = await container.read(companionPreferencesProvider.future);
    final custom = prefs.copyWith(
      backdropDim: 0.2,
      cinematicRevealGeneration: false,
      bubbleStyle: prefs.bubbleStyle.copyWith(
        aiBubble:
            prefs.bubbleStyle.aiBubble.copyWith(textColorValue: 0xFFFFFFFF),
      ),
    );
    await container.read(companionPreferencesProvider.notifier).save(custom);
    auth.switchAccount('B');
    final other = await container.read(companionPreferencesProvider.future);
    expect(other.cinematicRevealGeneration, isTrue);
    expect(other.bubbleStyle.aiBubble.textColorValue, isNull);
    auth.switchAccount('A');
    final restored = await container.read(companionPreferencesProvider.future);
    expect(restored.cinematicRevealGeneration, isFalse);
    expect(restored.bubbleStyle, custom.bubbleStyle);
    expect(restored.backdropDim, 0.2);
    await container
        .read(companionPreferencesProvider.notifier)
        .applyPreset(ChatBubbleStylePreset.auroraNight);
    final preset = container.read(companionPreferencesProvider).requireValue;
    expect(preset.bubbleStyle.aiBubble.textColorValue, 0xFFFFFFFF);
    expect(preset.bubbleStyle.userBubble.colorValue,
        ChatBubbleStylePreset.auroraNight.userBubble.colorValue);
  });

  testWidgets('小屏伴侣菜单设置双方字色和赏画，普通剧情偏好保持独立', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final char = container.read(characterListProvider).first;
    await container.read(companionDirectoryProvider.notifier).addFriend(char);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.starlightOracle),
        home: CompanionChatScreen(characterId: char.id),
      ),
    ));
    await tester.pumpAndSettle();
    final story = container.read(uiPreferencesProvider);
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('更多好友操作'));
    await tap(find.text('伴侣设置 · 模型与聊天外观'));
    await tap(find.byKey(const Key('companion_reveal_switch')));
    await tap(find.widgetWithText(ChoiceChip, '深蓝'));
    await tap(find.byKey(const Key('bubble_tab_user')));
    await tap(find.widgetWithText(ChoiceChip, '淡金'));
    await tap(find.byIcon(Icons.close_rounded).last);
    final prefs = container.read(companionPreferencesProvider).requireValue;
    expect(prefs.bubbleStyle.aiBubble.textColorValue, 0xFF153367);
    expect(prefs.bubbleStyle.userBubble.textColorValue, 0xFFFFE6A3);
    expect(prefs.cinematicRevealGeneration, isFalse);
    expect(
        container.read(uiPreferencesProvider).bubbleStyle, story.bubbleStyle);
    expect(container.read(uiPreferencesProvider).cinematicRevealGeneration,
        isTrue);
    final controller = container.read(companionChatProvider(char.id).notifier);
    final sending = controller.sendMessage(content: '晚安呀');
    await tester.pump(const Duration(milliseconds: 40));
    final layer = find.byKey(const Key('companion_messages_visibility_layer'));
    expect(tester.widget<AnimatedOpacity>(layer).opacity, 1);
    expect(tester.widget<Text>(find.text('晚安呀')).style!.color,
        const Color(0xFFFFE6A3));
    await tester.pump(const Duration(milliseconds: 250));
    expect(await sending, isTrue);
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<CinematicMessageReveal>(
                find.byType(CinematicMessageReveal))
            .every((widget) => !widget.animate),
        isTrue);
    await container
        .read(companionPreferencesProvider.notifier)
        .save(prefs.copyWith(cinematicRevealGeneration: true));
    container
        .read(uiPreferencesProvider.notifier)
        .setCinematicRevealGeneration(false);
    await tester.pumpAndSettle();
    final next = controller.sendMessage(content: '明天见');
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.widget<AnimatedOpacity>(layer).opacity, 0);
    await tester.pump(const Duration(milliseconds: 250));
    expect(await next, isTrue);
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<CinematicMessageReveal>(
                find.byType(CinematicMessageReveal))
            .any((widget) => widget.animate),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}
