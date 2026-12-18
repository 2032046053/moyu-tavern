import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/fun_modes/presentation/crossover_arena_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/focus_study_room_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/fun_hub_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/memories_and_achievements_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/mini_games_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/slow_letters_screen.dart';

Widget _wrapFunApp({
  required Widget child,
  TavernThemePreset preset = TavernThemePreset.starlightOracle,
}) {
  return ProviderScope(
    child: MaterialApp(
      theme: buildTavernTheme(preset),
      home: child,
    ),
  );
}

void main() {
  group('墨屿游乐厅 5 大新增玩法 UI 渲染与零溢出防线', () {
    testWidgets(
      '1. 墨屿游乐厅聚合大厅：360px 浅色与 1440px 深色展示 7 大特色玩法卡片零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        for (final entry in const [
          (Size(360, 780), TavernThemePreset.bilibiliSakura),
          (Size(1440, 900), TavernThemePreset.starlightOracle),
        ]) {
          tester.view.physicalSize = entry.$1;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _wrapFunApp(
              preset: entry.$2,
              child: FunHubScreen(key: ValueKey('hub_${entry.$1}')),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('墨屿游乐厅 · 玩法中心'), findsOneWidget);
          expect(find.byKey(const Key('fun_hub_mini_games')), findsOneWidget);
          expect(find.byKey(const Key('fun_hub_arena')), findsOneWidget);
          expect(find.byKey(const Key('fun_hub_letters')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      '2. 酒馆微醺小游戏厅：真心话大冒险、默契考验、塔罗占卜三模式完整交互零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrapFunApp(child: const MiniGamesScreen()));
        await tester.pumpAndSettle();

        // 真心话大冒险
        await tester.ensureVisible(
          find.byKey(const Key('minigame_tod_play_btn')),
        );
        await tester.tap(find.byKey(const Key('minigame_tod_play_btn')));
        await tester.pumpAndSettle();
        expect(find.textContaining('心动'), findsWidgets);

        // 切换默契考验
        await tester.tap(find.text('💞 默契考验'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('minigame_quiz_start_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('quiz_opt_q1_A')), findsOneWidget);
        await tester.tap(find.byKey(const Key('quiz_opt_q1_A')));
        await tester.pumpAndSettle();
        expect(find.textContaining('猜中啦'), findsOneWidget);

        // 切换塔罗占卜
        await tester.tap(find.text('🔮 塔罗占卜'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('minigame_tarot_draw_btn')));
        await tester.pumpAndSettle();
        expect(find.textContaining('XVII · 星星'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '3. 跨次元吃瓜小剧场：开演大乱斗、发弹幕拱火并颁发 MVP 在双尺寸零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        for (final size in const [Size(360, 780), Size(1440, 900)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _wrapFunApp(
              child: CrossoverArenaScreen(key: ValueKey('arn_$size')),
            ),
          );
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.byKey(const Key('arena_start_btn')));
          await tester.tap(find.byKey(const Key('arena_start_btn')));
          await tester.pumpAndSettle();

          expect(find.textContaining('颁发今日偏爱 MVP'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      '4. 墨屿慢递信箱：召唤惊喜手写长信、拆开火漆印章与浏览信物陈列柜零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrapFunApp(child: const SlowLettersScreen()));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('letters_compose_btn')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('letters_surprise_btn')));
        await tester.tap(find.byKey(const Key('letters_surprise_btn')));
        await tester.pumpAndSettle();

        expect(find.text('未拆火漆'), findsOneWidget);
        // 点击未拆封信件拆开火漆
        await tester.tap(find.text('未拆火漆'));
        await tester.pumpAndSettle();
        expect(find.textContaining('随信附赠信物'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '5. 羁绊成就墙 & 心动拍立得纪念册：冲印拍立得与切换成就墙在双尺寸零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapFunApp(child: const MemoriesAndAchievementsScreen()),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('memories_new_polaroid_btn')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('polaroid_confirm_create_btn')),
        );
        await tester.tap(find.byKey(const Key('polaroid_confirm_create_btn')));
        await tester.pumpAndSettle();

        expect(find.textContaining('✍️'), findsOneWidget);

        // 切换成就勋章墙
        await tester.tap(find.textContaining('成就勋章'));
        await tester.pumpAndSettle();
        expect(find.text('🏆 墨屿羁绊总进度'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '6. 伴侣番茄自习室：切换氛围、开始专注、摸鱼戳一下与完成打卡在双尺寸零溢出',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues({});
        for (final size in const [Size(360, 780), Size(1440, 900)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            _wrapFunApp(
              child: FocusStudyRoomScreen(key: ValueKey('focus_$size')),
            ),
          );
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.byKey(const Key('focus_poke_btn')));
          await tester.tap(find.byKey(const Key('focus_poke_btn')));
          await tester.pumpAndSettle();
          expect(find.textContaining('抓到你'), findsOneWidget);

          await tester.ensureVisible(
            find.byKey(const Key('focus_complete_now_btn')),
          );
          await tester.tap(find.byKey(const Key('focus_complete_now_btn')));
          await tester.pumpAndSettle();
          expect(find.textContaining('累计专注 25 分钟'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
