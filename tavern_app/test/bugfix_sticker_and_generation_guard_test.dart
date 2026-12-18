import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/platform/desktop_window_helper.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/desktop_chat_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/companion/presentation/companion_chat_screen.dart';
import 'package:tavern_app/features/companion/presentation/companion_controller.dart';
import 'package:tavern_app/features/companion/presentation/companion_group_chat_screen.dart';
import 'package:tavern_app/features/companion/presentation/companion_group_controller.dart';

void main() {
  group('三大核心 Bug 回归防线：伴侣贴纸发送 + 非赏画生成防误触打断与重生成', () {
    testWidgets(
      '伴侣私聊：打开萌宠贴纸面板并点击贴纸，能够真正关闭弹窗并发送贴纸消息上屏',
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
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: CompanionChatScreen(characterId: firstChar.id),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);

        // 打开贴纸选择器（先 pump 推进路由挂载，再 pump 推进底部弹窗上滑动画到位）
        await tester.tap(find.byKey(const Key('companion_sticker_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('萌宠表情贴纸'), findsOneWidget);

        // 真实点击第一个贴纸（此前会被内层 CompanionStickerArt 手势吞掉导致发不出去）
        await tester.tap(find.byKey(const Key('companion_sticker_item_shocked_fox')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);

        // 弹窗已关闭，且贴纸消息已写入聊天记录并收到角色专属贴纸回应
        expect(find.text('萌宠表情贴纸'), findsNothing);
        final msgs = container.read(companionChatProvider(firstChar.id)).messages;
        expect(
          msgs.any(
            (m) =>
                m.isUser &&
                m.msgType == 'sticker' &&
                m.payload['stickerId'] == 'shocked_fox',
          ),
          isTrue,
        );
        expect(
          msgs.any((m) => !m.isUser && m.content.contains('震惊小狐狸')),
          isTrue,
        );
      },
    );

    testWidgets(
      '伴侣群聊：打开群聊贴纸面板并点击贴纸，能够发送贴纸并收到群友回应',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final chars = container.read(characterListProvider).take(2).toList();
        final group = await container
            .read(companionGroupListProvider.notifier)
            .createGroup(name: '贴纸斗图小群', selectedCharacters: chars);
        expect(group, isNotNull);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: CompanionGroupChatScreen(groupId: group!.id),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('group_sticker_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('群聊萌宠贴纸'), findsOneWidget);

        await tester.tap(find.byKey(const Key('group_sticker_item_heart_spark')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(tester.takeException(), isNull);

        expect(find.text('群聊萌宠贴纸'), findsNothing);
        final msgs = container.read(companionGroupChatProvider(group.id)).messages;
        expect(
          msgs.any(
            (m) =>
                m.isUser &&
                m.msgType == 'sticker' &&
                m.payload['stickerId'] == 'heart_spark',
          ),
          isTrue,
        );
        expect(
          msgs.any((m) => !m.isUser && m.content.contains('心动满格')),
          isTrue,
        );
      },
    );

    testWidgets(
      'ChatInputBar 停止按钮双保险：发送后 800ms 宽限期防连点 + 首次轻点预备确认 + 二次点击才停止 + 3s 自动复位',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        var stopCount = 0;
        var generating = false;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: ChatInputBar(
                      isGenerating: generating,
                      accentColor: const Color(0xFFFB7299),
                      blur: 10,
                      onSend: (_) => true,
                      onSendVoice: (_, __) {},
                      onStop: () => stopCount++,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        // 模拟发送后切换为 isGenerating = true
        setHostState(() => generating = true);
        await tester.pump();

        // 1. 发送后 800ms 宽限期内误触连点：既不进入确认态也不停止
        await tester.tap(find.byKey(const Key('chat_send_or_stop_btn')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(stopCount, 0);
        expect(find.text('确认停止'), findsNothing);

        // 2. 过了 800ms 宽限期，首次轻点只展开「确认停止」而不直接打断
        await tester.pump(const Duration(milliseconds: 700));
        await tester.tap(find.byKey(const Key('chat_send_or_stop_btn')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(stopCount, 0);
        expect(find.text('确认停止'), findsOneWidget);

        // 3. 若 3 秒内未再次点击，自动复位回安全态
        await tester.pump(const Duration(milliseconds: 3100));
        expect(find.text('确认停止'), findsNothing);
        expect(stopCount, 0);

        // 4. 再次先点一次进入确认态，再点第二次真正触发 onStop
        await tester.tap(find.byKey(const Key('chat_send_or_stop_btn')));
        await tester.pump(const Duration(milliseconds: 180));
        expect(find.text('确认停止'), findsOneWidget);
        expect(stopCount, 0);

        await tester.tap(find.byKey(const Key('chat_send_or_stop_btn')));
        await tester.pump(const Duration(milliseconds: 180));
        expect(stopCount, 1);
      },
    );

    testWidgets(
      'ChatMessageItem 防误触重生成：生成中隐藏分支控件、单分支左滑不重生成、分支 + 号需二次点击确认',
      (WidgetTester tester) async {
        var regenCount = 0;
        var swipeDelta = 0;
        final singleBranchMsg = ChatMessage(
          id: 'ai_1',
          role: MessageRole.assistant,
          branches: const ['这是一段正在或刚刚生成的回复正文。'],
          createdAt: DateTime(2026, 12, 18),
        );

        Widget buildHost({
          required ChatMessage msg,
          required bool isGenerating,
        }) {
          return MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: ChatMessageItem(
                message: msg,
                characterName: '星野 奏',
                accentColor: const Color(0xFFFB7299),
                isLatestAssistant: true,
                isGenerating: isGenerating,
                prefs: const UiPreferences(),
                onSwipeBranch: (d) => swipeDelta = d,
                onRegenerate: () => regenCount++,
                onEdit: (_) {},
                onDelete: () {},
              ),
            ),
          );
        }

        // 1. 生成中：即使消息本身已非 isStreaming，也不应显示分支重生成 + 号
        await tester.pumpWidget(buildHost(msg: singleBranchMsg, isGenerating: true));
        await tester.pump();
        expect(find.byKey(const Key('branch_regenerate_btn')), findsNothing);

        // 2. 非生成态单分支：大力左滑绝不再静默触发 onRegenerate
        await tester.pumpWidget(buildHost(msg: singleBranchMsg, isGenerating: false));
        await tester.pump();
        expect(find.byKey(const Key('branch_regenerate_btn')), findsOneWidget);

        await tester.fling(find.byType(ChatMessageItem), const Offset(-240, 0), 800);
        await tester.pumpAndSettle();
        expect(regenCount, 0);

        // 3. 点击 + 号按钮：首次进入「确认重生成」，二次点击才真正触发
        await tester.tap(find.byKey(const Key('branch_regenerate_btn')));
        await tester.pump(const Duration(milliseconds: 180));
        expect(regenCount, 0);
        expect(find.text('确认重生成'), findsOneWidget);

        await tester.tap(find.byKey(const Key('branch_regenerate_btn')));
        await tester.pump(const Duration(milliseconds: 180));
        expect(regenCount, 1);

        // 4. 非生成态多分支：明确水平左滑可切换到已有下一分支，不触发重生成
        final multiBranchMsg = ChatMessage(
          id: 'ai_2',
          role: MessageRole.assistant,
          branches: const ['分支一正文内容', '分支二正文内容'],
          activeBranchIndex: 0,
          createdAt: DateTime(2026, 12, 18),
        );
        await tester.pumpWidget(buildHost(msg: multiBranchMsg, isGenerating: false));
        await tester.pump();

        // 轻微短距离划动不误切
        await tester.fling(find.byType(ChatMessageItem), const Offset(-30, 0), 300);
        await tester.pumpAndSettle();
        expect(swipeDelta, 0);

        // 明确大幅水平左滑切换至下一分支
        await tester.fling(find.byType(ChatMessageItem), const Offset(-180, 0), 900);
        await tester.pumpAndSettle();
        expect(swipeDelta, 1);
      },
    );

    testWidgets(
      'DesktopChatStage Esc 快捷键防误杀：生成中单按 Esc 仅提示不停止，2.5 秒内再按一次才停止',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        // 关闭赏画模式，复现玩家关赏画时的桌面端生成交互
        container.read(uiPreferencesProvider.notifier).setCinematicRevealGeneration(false);
        final firstChar = container.read(characterListProvider).first;
        final live2dCtrl = TavernLive2dController();
        addTearDown(live2dCtrl.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: DesktopChatStage(
                character: firstChar,
                live2dController: live2dCtrl,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);

        // 触发一条离线流式回复，进入生成态
        await container
            .read(chatSessionProvider(firstChar.id).notifier)
            .sendUserMessage('今晚月色真好');
        await tester.pump(const Duration(milliseconds: 50));
        expect(container.read(chatSessionProvider(firstChar.id)).isGenerating, isTrue);

        // 首次按 Esc：弹出确认提示，绝不立刻停止生成
        expect(desktopEscapeInterceptor, isNotNull);
        desktopEscapeInterceptor!.call();
        await tester.pump(const Duration(milliseconds: 120));
        expect(container.read(chatSessionProvider(firstChar.id)).isGenerating, isTrue);
        expect(find.textContaining('再按一次 Esc 确认停止'), findsOneWidget);

        // 2.5 秒内再次按 Esc：正式停止生成
        desktopEscapeInterceptor!.call();
        await tester.pump(const Duration(milliseconds: 120));
        expect(container.read(chatSessionProvider(firstChar.id)).isGenerating, isFalse);
      },
    );
  });
}
