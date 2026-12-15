import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/chat/presentation/widgets/cinematic_reveal_widgets.dart';
import 'package:tavern_app/features/companion/domain/companion_models.dart';
import 'package:tavern_app/features/companion/presentation/companion_chat_screen.dart';
import 'package:tavern_app/features/companion/presentation/companion_controller.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';

void main() {
  group('静谧赏画生成与优雅浮现动画测试', () {
    test('UiPreferences 默认开启静谧赏画浮现模式并支持持久化切换', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(
        container.read(uiPreferencesProvider).cinematicRevealGeneration,
        isTrue,
      );

      container
          .read(uiPreferencesProvider.notifier)
          .setCinematicRevealGeneration(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        container.read(uiPreferencesProvider).cinematicRevealGeneration,
        isFalse,
      );

      final sp = await SharedPreferences.getInstance();
      expect(sp.getBool('moyu_ui_cinematic_reveal'), isFalse);
    });

    testWidgets(
      '聊天室生成回复期间隐藏对话层释放清晰立绘，点击「暂看」立即恢复，成文后无报错',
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
              home: ChatScreen(characterId: firstChar.id),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 非生成状态下对话层完全可见，静谧浮层不出现
        final visBefore = tester.widget<AnimatedOpacity>(
          find.byKey(const Key('chat_messages_visibility_layer')),
        );
        expect(visBefore.opacity, 1.0);
        expect(
          find.byKey(const Key('cinematic_generating_overlay')),
          findsNothing,
        );

        // 发起一次真实生成：生成中对话层自动淡出隐藏（opacity == 0.0）清晰赏立绘
        final sendFuture = container
            .read(chatSessionProvider(firstChar.id).notifier)
            .sendUserMessage('今夜星光很亮，给我泡杯热红茶吧');
        await tester.pump(const Duration(milliseconds: 120));

        expect(
          container.read(chatSessionProvider(firstChar.id)).isGenerating,
          isTrue,
        );
        final visDuring = tester.widget<AnimatedOpacity>(
          find.byKey(const Key('chat_messages_visibility_layer')),
        );
        expect(visDuring.opacity, 0.0);
        expect(
          find.byKey(const Key('cinematic_generating_overlay')),
          findsOneWidget,
        );

        // 点击「暂看」立刻恢复可见
        await tester.tap(find.byKey(const Key('cinematic_peek_messages_btn')));
        await tester.pump(const Duration(milliseconds: 400));

        final visPeek = tester.widget<AnimatedOpacity>(
          find.byKey(const Key('chat_messages_visibility_layer')),
        );
        expect(visPeek.opacity, 1.0);
        expect(
          find.byKey(const Key('cinematic_generating_overlay')),
          findsNothing,
        );

        // 停止或等待生成完成，确保无异常
        container
            .read(chatSessionProvider(firstChar.id).notifier)
            .stopGeneration();
        unawaited(sendFuture);
        await tester.pumpAndSettle(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '外观与全局设置页展示「静谧赏画 · 成文优雅浮现」开关并可实时切换',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const AppSettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final switchFinder =
            find.byKey(const Key('settings_cinematic_reveal_switch'));
        await tester.scrollUntilVisible(
          switchFinder,
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(switchFinder, findsOneWidget);

        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(
          container.read(uiPreferencesProvider).cinematicRevealGeneration,
          isFalse,
        );
      },
    );

    testWidgets('CinematicMessageReveal 浮现动画完整播放零报错', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CinematicMessageReveal(
              animate: true,
              delay: Duration(milliseconds: 120),
              child: Text('优雅浮现的正文内容'),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.text('优雅浮现的正文内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('角色好友 / 伴侣日常聊天与跨模式记忆共享测试', () {
    test('CompanionSharedMemoryModel 正确解析酒馆剧情记忆、关系状态与近期片段', () {
      final model = CompanionSharedMemoryModel.fromJson({
        'hasTavernSession': true,
        'tavernChatId': 'chat_123',
        'tavernMemoryNote': '在雨夜钟楼许下星海之约',
        'tavernMergedSummary': '两人联手解开了古老星盘的秘密',
        'companionMemoryNote': '日常聊天约好周末一起吃草莓圣代',
        'storyState': {
          'relationshipStage': '挚爱伴侣',
          'affinity': 88,
          'trust': 92,
          'location': '星海观景台',
        },
        'recentTavernHighlights': [
          '旅人：不管走多远我都不会放手。',
          '角色：那你可不准食言哦。',
        ],
      });

      expect(model.hasTavernSession, isTrue);
      expect(model.hasAnyTavernMemory, isTrue);
      expect(model.tavernMemoryNote, contains('星海之约'));
      expect(model.tavernMergedSummary, contains('古老星盘'));
      expect(model.storyState['relationshipStage'], '挚爱伴侣');
      expect(model.storyState['affinity'], 88);
      expect(model.storyState['trust'], 92);
      expect(model.storyState['location'], '星海观景台');
      expect(model.companionMemoryNote, contains('草莓圣代'));
      expect(model.recentTavernHighlights.length, 2);
    });

    testWidgets(
      '手机端通过底部「伴侣」入口添加好友，桌面宽屏左翼导航栏与矢量图标均正常展示',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => const CharacterShelfScreen(),
            ),
            GoRoute(
              path: '/companion/:id',
              builder: (_, st) => CompanionChatScreen(
                characterId: st.pathParameters['id'] ?? '',
              ),
            ),
            GoRoute(
              path: '/chat/:id',
              builder: (_, st) => ChatScreen(
                characterId: st.pathParameters['id'] ?? '',
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 点击底部「伴侣」Tab
        expect(
          find.byKey(const Key('mobile_bottom_nav_companion')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('mobile_bottom_nav_companion')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('companion_directory_scroll')),
          findsOneWidget,
        );

        // 点击加好友弹窗并添加第一个角色
        await tester.tap(find.byKey(const Key('companion_add_friend_btn')));
        await tester.pumpAndSettle();
        expect(find.text('新的相遇 · 添加角色为好友'), findsOneWidget);

        await tester.tap(find.text('加好友').last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 应已跳转到该角色的伴侣日常私聊页
        expect(find.byKey(const Key('companion_chat_input')), findsOneWidget);
        expect(
          container.read(companionDirectoryProvider).companions,
          isNotEmpty,
        );

        // 返回首页并切至桌面宽屏 1440x900，验证左翼「伴侣好友」矢量导航项与零溢出
        await tester.tap(find.byKey(const Key('companion_back_btn')));
        await tester.pumpAndSettle();

        tester.view.physicalSize = const Size(1440, 900);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('desktop_rail_nav_companion')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('desktop_rail_icon_companion')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '伴侣日常私聊支持发消息、已读标、展开8宫格发位置卡片、查看记忆与TA的手机浮窗（零溢出）',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final firstChar = container.read(characterListProvider).first;

        await container
            .read(companionDirectoryProvider.notifier)
            .addFriend(firstChar);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: CompanionChatScreen(characterId: firstChar.id),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 1. 发送一条日常消息，等待离线兜底回复错峰浮现完成
        await tester.enterText(
          find.byKey(const Key('companion_chat_input')),
          '刚下班好累呀，今晚一起开两把吗？',
        );
        await tester.tap(find.byKey(const Key('companion_send_btn')));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
        expect(find.text('刚下班好累呀，今晚一起开两把吗？'), findsOneWidget);
        expect(find.text('已读'), findsWidgets);

        // 2. 展开底部 8 宫格互动面板并发送位置卡片
        await tester.tap(find.byKey(const Key('companion_plus_tray_btn')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('companion_plus_tray_grid')),
          findsOneWidget,
        );

        await tester.tap(find.text('发位置'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('猫咖角落窗边'));
        await tester.pumpAndSettle(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
        expect(find.text('猫咖角落窗边'), findsOneWidget);
        expect(find.text('分享了位置给 TA'), findsOneWidget);

        // 3. 打开「记忆」共享浮窗
        await tester.tap(find.byKey(const Key('companion_memory_pill')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('跨模式共享记忆'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.close_rounded).first);
        await tester.pumpAndSettle();

        // 4. 打开「TA 的手机」动态浮窗
        await tester.tap(find.byKey(const Key('companion_phone_pill')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('${firstChar.name} 的手机'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.close_rounded).first);
        await tester.pumpAndSettle();

        // 5. 切到桌面宽屏（1440x900）验证伴侣居中精致舞台同样零溢出
        tester.view.physicalSize = const Size(1440, 900);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('companion_chat_input')), findsOneWidget);
      },
    );
  });
}
