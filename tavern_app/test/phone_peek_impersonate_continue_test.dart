import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/galgame_theater_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/chat/presentation/widgets/session_control_drawer.dart';
import 'package:tavern_app/features/chat/presentation/widgets/tavern_phone_and_impersonate_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/worldline_and_group_sheets.dart';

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

    testWidgets(
      '4. 气泡长按与右键菜单同时提供「续写这一段」与「重写此条回复」，回调互不混淆且 360x640 短屏可滚零溢出',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var continueCount = 0;
        var rewriteCount = 0;
        final msg = ChatMessage(
          id: 'ai_bubble_1',
          role: MessageRole.assistant,
          branches: const ['夜风拂过木窗，她将温热的红茶推到你手边。'],
          createdAt: DateTime(2026, 12, 25, 22, 0),
        );

        await tester.pumpWidget(
          _wrapApp(
            SingleChildScrollView(
              child: ChatMessageItem(
                message: msg,
                characterName: '白露 绯羽',
                accentColor: const Color(0xFFFB7299),
                prefs: const UiPreferences(readingMode: ReadingMode.bubble),
                isLatestAssistant: true,
                isGenerating: false,
                onSwipeBranch: (_) {},
                onRegenerate: () => rewriteCount++,
                onContinueMessage: () => continueCount++,
                onPlayVoice: () {},
                onPeekInnerThought: () {},
                onCreatePolaroid: () {},
                onCreateQuotePoster: () {},
                onGenerateIllustration: () {},
                onForkWorldline: () {},
                onEdit: (_) {},
                onDelete: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) 长按气泡弹出操作面板：同时存在「续写这一段」与「重写此条回复」且点击续写仅触发 onContinueMessage
        await tester.longPress(find.textContaining('她将温热的红茶推到你手边'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('action_continue_message')), findsOneWidget);
        expect(find.byKey(const Key('action_rewrite_message')), findsOneWidget);
        await tester.tap(find.byKey(const Key('action_continue_message')));
        await tester.pumpAndSettle();
        expect(continueCount, 1);
        expect(rewriteCount, 0);

        // 2) 再次长按点击「重写此条回复」仅触发 onRegenerate
        await tester.longPress(find.textContaining('她将温热的红茶推到你手边'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('action_rewrite_message')));
        await tester.pumpAndSettle();
        expect(continueCount, 1);
        expect(rewriteCount, 1);

        // 3) 桌面右键菜单同样同时包含「续写这一段」与「重写此条回复」
        final center = tester.getCenter(find.textContaining('她将温热的红茶推到你手边'));
        final gesture = await tester.startGesture(
          center,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.textContaining('续写这一段'), findsOneWidget);
        expect(find.textContaining('重写此条回复'), findsOneWidget);
        await tester.tap(find.textContaining('续写这一段'));
        await tester.pumpAndSettle();
        expect(continueCount, 2);
        expect(rewriteCount, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '5. 同卡「开启新聊天」在右栏抽屉(306px)、/new 斜杠指令与多开场白确认弹窗均可用且零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(380, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var drawerNewChatTapped = false;
        var drawerHistoryTapped = false;
        var slashNewChatTapped = false;
        ({String title, bool archiveCurrent, int openingBranchIndex})?
            dialogResult;

        await tester.pumpWidget(
          _wrapApp(
            Column(
              children: [
                Expanded(
                  child: Center(
                    child: SizedBox(
                      width: 306,
                      child: SessionControlDrawer(
                        character: _char(),
                        embedded: true,
                        onStartNewChat: () => drawerNewChatTapped = true,
                        onOpenWorldlines: () => drawerHistoryTapped = true,
                      ),
                    ),
                  ),
                ),
                Builder(
                  builder: (ctx) => TextButton(
                    key: const Key('open_new_chat_dialog_test_btn'),
                    onPressed: () async {
                      dialogResult = await showStartNewChatDialog(
                        ctx,
                        characterName: '白露 绯羽',
                        accentColor: const Color(0xFFFB7299),
                        openingGreetings: const [
                          '开场白一：夜色降临。',
                          '开场白二：清晨阳光。',
                        ],
                        currentMessageCount: 6,
                      );
                    },
                    child: const Text('测试弹窗'),
                  ),
                ),
                ChatInputBar(
                  isGenerating: false,
                  accentColor: const Color(0xFFFB7299),
                  blur: 8,
                  characterId: 'char_feiyu',
                  characterName: '白露 绯羽',
                  onStartNewChat: () => slashNewChatTapped = true,
                  onSend: (_) => true,
                  onSendVoice: (_, __) {},
                  onStop: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 右栏 306px 抽屉内「开启新聊天」与「历史对话」按钮均清晰可见且零溢出
        await tester.tap(find.byKey(const Key('drawer_start_new_chat_btn')));
        await tester.pump();
        expect(drawerNewChatTapped, isTrue);

        await tester.tap(find.byKey(const Key('drawer_open_worldlines_btn')));
        await tester.pump();
        expect(drawerHistoryTapped, isTrue);

        // /new 斜杠指令触发开启新聊天
        final field = find.byType(TextField).last;
        await tester.enterText(field, '/new');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('slash_cmd_new')));
        await tester.pumpAndSettle();
        expect(slashNewChatTapped, isTrue);

        // 确认弹窗支持命名、保留归档开关与多开场白选择
        await tester.tap(find.byKey(const Key('open_new_chat_dialog_test_btn')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('start_new_chat_title_input')),
          '校园初遇线',
        );
        await tester.tap(find.text('开场白 2'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('start_new_chat_confirm_btn')));
        await tester.pumpAndSettle();
        expect(dialogResult, isNotNull);
        expect(dialogResult!.title, '校园初遇线');
        expect(dialogResult!.archiveCurrent, isTrue);
        expect(dialogResult!.openingBranchIndex, 1);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
