import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/galgame_theater_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/tavern_phone_and_impersonate_sheets.dart';

Widget _wrapApp(Widget child) {
  return ProviderScope(
    child: MaterialApp(
      theme: buildTavernTheme(TavernThemePreset.starlightOracle),
      home: Scaffold(body: child),
    ),
  );
}

CharacterCardModel _char() {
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
  group('2025-2026 酒馆热门三连玩法（查手机 / 替身代写 / 无缝续写）前端回归验证', () {
    testWidgets(
      '1. 偷看 TA 的手机在 360px 窄屏全 4 个 App 标签切换、进入私聊并一键引入剧情零溢出',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final snapshot = TavernPlayExtrasApi.buildLocalFallbackPhone(
          characterName: '白露 绯羽',
          userName: '旅人',
          affinity: 88,
          location: '温馨小公寓',
          mood: '耳尖泛红',
        );
        String? mentioned;

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showCharacterPhonePeekSheet(
                    ctx,
                    characterId: 'char_feiyu',
                    characterName: '白露 绯羽',
                    accentColor: const Color(0xFFFB7299),
                    initialSnapshot: snapshot,
                    onMentionInChat: (txt) => mentioned = txt,
                  ),
                  child: const Text('偷看手机'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('偷看手机'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('character_phone_peek_sheet')), findsOneWidget);
        expect(find.textContaining('特别关心'), findsOneWidget);

        // 点进第 1 条私信对话，查看气泡后切到搜索标签
        await tester.tap(find.byKey(const Key('phone_chat_thread_0')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('phone_mention_chat_btn')), findsOneWidget);

        // 切到备忘录与购物车验证零溢出
        await tester.tap(find.byKey(const Key('phone_tab_notes')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('phone_mention_note_0')), findsOneWidget);

        await tester.tap(find.byKey(const Key('phone_tab_cart')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('phone_mention_cart_0')), findsOneWidget);

        // 切到搜索记录并点击「提起」联动主线剧情
        await tester.tap(find.byKey(const Key('phone_tab_searches')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('phone_mention_search_0')));
        await tester.pumpAndSettle();

        expect(mentioned, isNotNull);
        expect(mentioned, contains('白露 绯羽'));
        expect(mentioned, contains('偷偷查了'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '2. AI 替身代写抽屉在 360px 窄屏切换文风、输入方向提示、填入微调与直接发送零溢出',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        String? filled;
        String? sent;

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showImpersonateComposerSheet(
                    ctx,
                    characterId: 'char_feiyu',
                    characterName: '白露 绯羽',
                    accentColor: const Color(0xFFFB7299),
                    onFillInput: (t) => filled = t,
                    onSendDirectly: (t) => sent = t,
                  ),
                  child: const Text('打开替身代写'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开替身代写'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('impersonate_composer_sheet')), findsOneWidget);

        // 切换「直球推进」文风并点填入微调
        await tester.tap(find.byKey(const Key('impersonate_style_bold')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('impersonate_fill_btn')));
        await tester.pumpAndSettle();
        expect(filled, isNotNull);
        expect(filled, contains('白露 绯羽'));

        // 重新打开并输入关键词后点直接发送
        await tester.tap(find.text('打开替身代写'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('impersonate_hint_input')),
          '递给你一杯热红酒',
        );
        await tester.tap(find.byKey(const Key('impersonate_regen_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('impersonate_send_btn')));
        await tester.pumpAndSettle();
        expect(sent, contains('热红酒'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '3. 输入栏 /phone /impersonate /continue 斜杠指令与 Galgame 单行续写按钮零遮挡触发',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(380, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var phoneOpened = false;
        var impersonateOpened = false;
        var continuedFromSlash = false;
        String? continuedFromGalgameId;

        final msgs = <ChatMessage>[
          ChatMessage(
            id: 'g_1',
            role: MessageRole.assistant,
            branches: const ['「窗外好像开始下细雨了，你要不要再多坐一会儿？」'],
            createdAt: DateTime(2026, 12, 25, 6, 30),
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            Column(
              children: [
                Expanded(
                  child: GalgameTheaterStage(
                    character: _char(),
                    messages: msgs,
                    isGenerating: false,
                    onSelectChoice: (_) {},
                    onContinueLatest: (m) => continuedFromGalgameId = m.id,
                    onRegenerate: () {},
                  ),
                ),
                ChatInputBar(
                  isGenerating: false,
                  accentColor: const Color(0xFFFB7299),
                  blur: 8,
                  characterId: 'char_feiyu',
                  characterName: '白露 绯羽',
                  onOpenPhonePeek: () => phoneOpened = true,
                  onOpenImpersonate: () => impersonateOpened = true,
                  onContinueLatest: () => continuedFromSlash = true,
                  onSend: (_) => true,
                  onSendVoice: (_, __) {},
                  onStop: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Galgame 单行工具栏依然严控单行高度 <= 32px，并支持点击「续写」
        final barRect =
            tester.getRect(find.byKey(const Key('galgame_mini_actions_bar')));
        expect(barRect.height, lessThanOrEqualTo(32.0));
        await tester.ensureVisible(find.text('续写'));
        await tester.tap(find.text('续写'));
        await tester.pump();
        expect(continuedFromGalgameId, 'g_1');

        // 依次触发 /phone、/impersonate、/continue 斜杠指令
        final field = find.byType(TextField).last;
        await tester.enterText(field, '/ph');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('slash_cmd_phone')));
        await tester.pumpAndSettle();
        expect(phoneOpened, isTrue);

        await tester.enterText(field, '/imp');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('slash_cmd_impersonate')));
        await tester.pumpAndSettle();
        expect(impersonateOpened, isTrue);

        await tester.enterText(field, '/con');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('slash_cmd_continue')));
        await tester.pumpAndSettle();
        expect(continuedFromSlash, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
