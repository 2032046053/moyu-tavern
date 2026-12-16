import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/companion/domain/companion_models.dart';
import 'package:tavern_app/features/companion/presentation/companion_chat_screen.dart';
import 'package:tavern_app/features/companion/presentation/companion_group_chat_screen.dart';
import 'package:tavern_app/features/companion/presentation/companion_group_controller.dart';
import 'package:tavern_app/shared/widgets/tavern_portrait_image.dart';

void main() {
  group('伴侣升级：气泡头像、贴纸与群聊测试', () {
    test('CompanionStickerOption 包含新增萌宠贴纸', () {
      final ids = CompanionStickerOption.catalog.map((e) => e.id).toSet();
      expect(
        ids,
        containsAll(<String>[
          'hug_cat',
          'blush_shy',
          'cheers_milk_tea',
          'sleepy_yawn',
          'sparkle_star',
          'cry_tears',
          'love_heart',
          'peek_curious',
        ]),
      );
    });

    testWidgets(
      'CompanionChatScreen AI 气泡渲染 TavernUserAvatar 且贴纸按钮可打开选择器',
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

        // 发送一条消息以触发本地兜底的 AI 气泡回复
        await tester.enterText(
          find.byKey(const Key('companion_chat_input')),
          '早安呀',
        );
        await tester.tap(find.byKey(const Key('companion_send_btn')));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);

        // 顶部胶囊 1 个头像 + 至少 1 条 AI 气泡头像 => >= 2
        expect(find.byType(TavernUserAvatar).evaluate().length, greaterThanOrEqualTo(2));

        // 点击输入栏快捷贴纸按钮，打开贴纸选择器
        await tester.tap(find.byKey(const Key('companion_sticker_btn')));
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('萌宠表情贴纸'), findsOneWidget);
      },
    );

    testWidgets(
      'CompanionGroupChatScreen 渲染群成员 @点名栏并支持发送消息与头像气泡',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final chars = container.read(characterListProvider).take(2).toList();
        expect(chars.length, 2);

        final group = await container
            .read(companionGroupListProvider.notifier)
            .createGroup(name: '测试双人小群', selectedCharacters: chars);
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

        expect(find.text('测试双人小群'), findsOneWidget);
        expect(find.byKey(Key('group_mention_${chars[0].id}')), findsOneWidget);
        expect(find.byKey(Key('group_mention_${chars[1].id}')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('group_chat_input')),
          '大家早上好！',
        );
        await tester.tap(find.byKey(const Key('group_send_btn')));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);

        // 群成员回复气泡中展示角色名与头像，且具备壁纸、回复模式与续聊按钮
        expect(find.text(chars[0].name), findsWidgets);
        expect(find.byType(TavernUserAvatar), findsWidgets);
        expect(find.byKey(const Key('group_bg_btn')), findsOneWidget);
        expect(find.byKey(const Key('group_reply_mode_btn')), findsOneWidget);
        expect(find.byKey(const Key('group_nudge_btn')), findsOneWidget);

        // 点击「让TA们继续聊」触发续聊气泡
        await tester.tap(find.byKey(const Key('group_nudge_btn')));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('今天过得怎么样'), findsOneWidget);
      },
    );
  });
}
