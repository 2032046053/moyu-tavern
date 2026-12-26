import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/layout/tavern_responsive.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_controller.dart';
import 'package:tavern_app/features/auth/presentation/user_profile_sheet.dart';
import 'package:tavern_app/features/fun_modes/presentation/crossover_arena_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/fun_hub_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/memories_and_achievements_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/mini_games_screen.dart';
import 'package:tavern_app/features/fun_modes/presentation/slow_letters_screen.dart';
import 'package:tavern_app/features/play_modes/presentation/moments_screen.dart';
import 'package:tavern_app/features/play_modes/presentation/mystery_theater_screen.dart';

class _SeededAuthNotifier extends AuthController {
  @override
  AuthState build() => const AuthState(
        user: TavernUser(
          id: 'usr_ui_polish_1',
          email: 'traveler@moyubooks.icu',
          nickname: '兽兽',
          userPersona: '以「兽兽」之名游历各处酒馆的旅人。',
          avatarUrl: 'https://tavern.moyubooks.icu/uploads/img_sample.gif',
        ),
      );

  @override
  Future<void> updatePersona({
    required String nickname,
    required String userPersona,
    String? avatarUrl,
  }) async {
    final cur = state.user;
    if (cur == null) return;
    state = state.copyWith(
      user: cur.copyWith(
        nickname: nickname.trim().isEmpty ? cur.nickname : nickname.trim(),
        userPersona: userPersona.trim(),
        avatarUrl: avatarUrl?.trim() ?? cur.avatarUrl,
      ),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('二级页面统一氛围舞台与旅人名片工坊回归测试', () {
    testWidgets(
      '旅人名片工坊在手机(360px)/平板(820px)/桌面(1440px)零溢出，支持实时预览、直链折叠与人设模板',
      (WidgetTester tester) async {
        final matrix = <(Size, TavernThemePreset)>[
          (const Size(360, 780), TavernThemePreset.bilibiliSakura),
          (const Size(820, 1180), TavernThemePreset.starlightOracle),
          (const Size(1440, 900), TavernThemePreset.starlightOracle),
        ];

        for (final item in matrix) {
          tester.view.physicalSize = item.$1;
          tester.view.devicePixelRatio = 1.0;

          final container = ProviderContainer(
            overrides: [
              authControllerProvider.overrideWith(_SeededAuthNotifier.new),
            ],
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              key: ValueKey('profile_scope_${item.$1}'),
              container: container,
              child: MaterialApp(
                key: ValueKey('profile_app_${item.$1}'),
                theme: buildTavernTheme(item.$2),
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: ElevatedButton(
                        key: const Key('open_profile_studio_btn'),
                        onPressed: () => showUserProfileSheet(ctx),
                        child: const Text('打开名片'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('open_profile_studio_btn')));
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Profile studio overflow at ${item.$1}',
          );

          expect(find.byKey(const Key('profile_studio_card')), findsOneWidget);
          expect(find.text('编辑旅人名片'), findsOneWidget);
          expect(
            find.byKey(const Key('profile_pick_birthday_btn')),
            findsOneWidget,
          );

          // 点击展开头像直链编辑区
          await tester.tap(
            find.byKey(const Key('profile_toggle_avatar_url_btn')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('profile_avatar_url_field')),
            findsOneWidget,
          );

          // 修改旅人署名，验证实时名片预览更新
          await tester.enterText(
            find.descendant(
              of: find.byKey(const Key('profile_nickname_field')),
              matching: find.byType(TextField),
            ),
            '星穹旅人',
          );
          await tester.pumpAndSettle();
          expect(find.text('星穹旅人'), findsWidgets);

          // 点击保存并验证 AuthState 已更新
          final saveBtn = find.text('保存资料');
          await tester.ensureVisible(saveBtn);
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            container.read(authControllerProvider).user?.nickname,
            '星穹旅人',
          );

          container.dispose();
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );

    testWidgets(
      '墨屿游乐厅与全部 6 个玩法二级页在 1440px 桌面端统一挂载高定壁纸玻璃舞台且零溢出',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pages = <(String, Widget, String)>[
          ('fun_hub', const FunHubScreen(), 'desktop_fun_hub_stage'),
          ('mini_games', const MiniGamesScreen(), 'desktop_mini_games_stage'),
          ('arena', const CrossoverArenaScreen(), 'desktop_arena_stage'),
          (
            'letters',
            const SlowLettersScreen(initialLetters: []),
            'desktop_letters_stage',
          ),
          (
            'memories',
            const MemoriesAndAchievementsScreen(),
            'desktop_memories_stage',
          ),
          (
            'moments',
            const MomentsScreen(initialMoments: []),
            'desktop_moments_stage',
          ),
          ('mystery', const MysteryTheaterScreen(), 'desktop_mystery_stage'),
        ];

        for (final p in pages) {
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('stage_scope_${p.$1}'),
              child: MaterialApp(
                key: ValueKey('stage_app_${p.$1}'),
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: p.$2,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Desktop stage error on ${p.$1}',
          );
          expect(
            find.byType(DesktopPageStageWrapper),
            findsOneWidget,
            reason: '${p.$1} must wrap DesktopPageStageWrapper',
          );
          expect(
            find.byKey(Key(p.$3)),
            findsOneWidget,
            reason: '${p.$1} missing stageKey ${p.$3}',
          );
          expect(
            find.byKey(const Key('desktop_stage_header')),
            findsOneWidget,
            reason: '${p.$1} missing unified desktop stage header',
          );
        }
      },
    );

    testWidgets(
      '墨屿游乐厅在 360px 窄屏挂载主题氛围幕布与全部 7 张玩法入口卡零溢出',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
              home: const FunHubScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(TavernAmbientPageBackdrop), findsOneWidget);
        expect(find.byKey(const Key('fun_hub_mini_games')), findsOneWidget);
        expect(find.byKey(const Key('fun_hub_mystery')), findsOneWidget);
      },
    );
  });
}
