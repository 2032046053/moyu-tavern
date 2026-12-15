import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/chat_scroll_anchor.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';

void main() {
  group('P0 聊天稳态保障（草稿防丢 / 加权锚定定位 / 未读计数）', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      ChatDraftStore.instance.resetForTest();
    });

    testWidgets('P0-3 发送返回 false（网络失败）时保留输入框内容与持久化草稿不丢稿',
        (WidgetTester tester) async {
      var attempt = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatInputBar(
                draftKey: 'usr_1::char_1::chat_1',
                isGenerating: false,
                accentColor: Colors.pinkAccent,
                blur: 8,
                onSend: (text) async {
                  attempt++;
                  return attempt >= 2;
                },
                onSendVoice: (_, __) {},
                onStop: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '这是一段辛苦手写的长剧情行动描写');
      await tester.pump();

      // 第一次发送模拟失败（返回 false）：输入框与草稿必须完整保留
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();

      final fieldAfterFail = tester.widget<TextField>(find.byType(TextField));
      expect(fieldAfterFail.controller?.text, '这是一段辛苦手写的长剧情行动描写');
      expect(
        await ChatDraftStore.instance.read('usr_1::char_1::chat_1'),
        '这是一段辛苦手写的长剧情行动描写',
      );

      // 第二次重试发送成功（返回 true）：清空输入框与草稿
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();

      final fieldAfterSuccess =
          tester.widget<TextField>(find.byType(TextField));
      expect(fieldAfterSuccess.controller?.text, '');
      expect(await ChatDraftStore.instance.read('usr_1::char_1::chat_1'), '');
    });

    testWidgets('P0-3 draftKey 从角色级升级为会话级时无缝继承已打字内容',
        (WidgetTester tester) async {
      final keyNotifier = ValueNotifier<String>('usr_1::char_1');

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ValueListenableBuilder<String>(
                valueListenable: keyNotifier,
                builder: (_, draftKey, __) => ChatInputBar(
                  draftKey: draftKey,
                  isGenerating: false,
                  accentColor: Colors.pinkAccent,
                  blur: 8,
                  onSend: (_) => true,
                  onSendVoice: (_, __) {},
                  onStop: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '异步加载会话前已打的草稿');
      await tester.pump();

      // 模拟远端会话加载完毕，draftKey 细化为带 sessionId 的会话键
      keyNotifier.value = 'usr_1::char_1::chat_999';
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text, '异步加载会话前已打的草稿');
      expect(
        await ChatDraftStore.instance.read('usr_1::char_1::chat_999'),
        '异步加载会话前已打的草稿',
      );
      keyNotifier.dispose();
    });

    test('P0-2 加权定位估算相比线性索引能区分超长回复与短气泡', () {
      final shortMsg = ChatMessage(
        id: 'm1',
        role: MessageRole.user,
        branches: const ['你好'],
        createdAt: DateTime(2026, 12, 15),
      );
      final targetMsg = ChatMessage(
        id: 'm2',
        role: MessageRole.assistant,
        branches: const ['目标回复'],
        createdAt: DateTime(2026, 12, 15),
      );
      final hugeNewerMsg = ChatMessage(
        id: 'm3',
        role: MessageRole.assistant,
        branches: [List.filled(60, '这是一段非常长的沉浸式剧场描写。').join()],
        statusData: const CharacterStatusData(
          timeText: '夜',
          location: '酒馆',
          mood: '温柔',
          affinity: 80,
          innerThought: '内心独白',
        ),
        createdAt: DateTime(2026, 12, 15),
      );

      final offset = ChatScrollAnchorCoordinator.estimateWeightedTargetOffset(
        messages: [shortMsg, targetMsg, hugeNewerMsg],
        targetIndex: 1,
        maxScrollExtent: 1000,
      );
      // 因为比 m2 更新的 m3 非常长，在 reverse 列表中 m2 距离底部应明显大于纯线性 500px
      expect(offset, greaterThan(680));
    });
  });
}
