import '../android_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/auth/presentation/auth_screen.dart';
import '../../features/characters/presentation/character_shelf_screen.dart';
import '../../features/characters/presentation/create_tavern_screen.dart';
import '../../features/chat/presentation/chat_screen.dart';
import '../../features/companion/presentation/companion_chat_screen.dart';
import '../../features/companion/presentation/companion_group_chat_screen.dart';
import '../../features/fun_modes/presentation/crossover_arena_screen.dart';
import '../../features/fun_modes/presentation/focus_study_room_screen.dart';
import '../../features/fun_modes/presentation/fun_hub_screen.dart';
import '../../features/fun_modes/presentation/memories_and_achievements_screen.dart';
import '../../features/fun_modes/presentation/mini_games_screen.dart';
import '../../features/fun_modes/presentation/slow_letters_screen.dart';
import '../../features/play_modes/presentation/moments_screen.dart';
import '../../features/play_modes/presentation/mystery_theater_screen.dart';
import '../../features/play_modes/presentation/voice_call_screen.dart';
import '../../features/plugins/presentation/plugin_center_screen.dart';
import '../../features/presets/presentation/preset_manager_screen.dart';
import '../../features/settings/presentation/app_settings_screen.dart';
import '../../features/settings/presentation/model_hub_screen.dart';
import '../../features/settings/presentation/new_player_guide_screen.dart';
import '../../features/wallet/presentation/wallet_screen.dart';
import '../../features/worldbook/presentation/import_worldbook_screen.dart';

class _RouterRefreshNotifier extends ChangeNotifier {
  _RouterRefreshNotifier(Ref ref) {
    ref.listen<AuthState>(
      authControllerProvider,
      (prev, next) {
        if (prev?.isAuthenticated != next.isAuthenticated) {
          notifyListeners();
        }
      },
    );
  }
}

CustomTransitionPage<void> _smoothSlidePage({
  required LocalKey key,
  required Widget child,
  Offset beginOffset = const Offset(0.045, 0),
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: beginOffset,
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

final appRouterProvider = Provider<GoRouter>((ref) {
  final refreshNotifier = _RouterRefreshNotifier(ref);
  ref.onDispose(refreshNotifier.dispose);

  return GoRouter(
    navigatorKey: updateNavigatorKey,
    initialLocation: '/auth',
    refreshListenable: refreshNotifier,
    redirect: (context, state) {
      final isAuthenticated = ref.read(authControllerProvider).isAuthenticated;
      final isGoingToAuth = state.matchedLocation == '/auth';

      if (!isAuthenticated && !isGoingToAuth) {
        return '/auth';
      }
      if (isAuthenticated && isGoingToAuth) {
        return '/';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/auth',
        name: 'auth',
        builder: (context, state) => const AuthScreen(),
      ),
      GoRoute(
        path: '/',
        name: 'shelf',
        builder: (context, state) => const CharacterShelfScreen(),
      ),
      GoRoute(
        path: '/settings',
        name: 'settings',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const AppSettingsScreen(),
        ),
      ),
      GoRoute(
        path: '/model-hub',
        name: 'model_hub',
        pageBuilder: (context, state) {
          final tab = state.uri.queryParameters['tab']?.trim().toLowerCase();
          return _smoothSlidePage(
            key: state.pageKey,
            child: ModelHubScreen(initialTab: tab == 'tts' ? 1 : 0),
          );
        },
      ),
      GoRoute(
        path: '/guide',
        name: 'guide',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const NewPlayerGuideScreen(),
        ),
      ),
      GoRoute(
        path: '/wallet',
        name: 'wallet',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const WalletScreen(),
        ),
      ),
      GoRoute(
        path: '/presets',
        name: 'presets',
        pageBuilder: (context, state) {
          final charId = state.uri.queryParameters['characterId'];
          final presetId = state.uri.queryParameters['presetId'];
          return _smoothSlidePage(
            key: state.pageKey,
            child: PresetManagerScreen(
              characterId: charId,
              initialPresetId: presetId,
            ),
          );
        },
      ),
      GoRoute(
        path: '/plugins',
        name: 'plugins',
        pageBuilder: (context, state) {
          final charId = state.uri.queryParameters['characterId'];
          return _smoothSlidePage(
            key: state.pageKey,
            child: PluginCenterScreen(activeCharacterId: charId),
          );
        },
      ),
      GoRoute(
        path: '/import-worldbook',
        name: 'import_worldbook',
        pageBuilder: (context, state) {
          final charId = state.uri.queryParameters['characterId'];
          return _smoothSlidePage(
            key: state.pageKey,
            child: ImportWorldbookScreen(initialBindCharacterId: charId),
            beginOffset: const Offset(0, 0.05),
          );
        },
      ),
      GoRoute(
        path: '/create-tavern',
        name: 'create_tavern',
        pageBuilder: (context, state) {
          final autoOpenImport =
              state.uri.queryParameters['import'] == '1';
          final editingCharId = state.uri.queryParameters['edit'];
          return _smoothSlidePage(
            key: state.pageKey,
            child: CreateTavernScreen(
              autoOpenJsonImport: autoOpenImport,
              editingCharacterId: editingCharId,
            ),
            beginOffset: const Offset(0, 0.055),
          );
        },
      ),
      GoRoute(
        path: '/chat/:characterId',
        name: 'chat',
        pageBuilder: (context, state) {
          final characterId = state.pathParameters['characterId'] ?? '';
          final autoOpenNewChat =
              state.uri.queryParameters['newChat'] == '1';
          return _smoothSlidePage(
            key: state.pageKey,
            child: ChatScreen(
              characterId: characterId,
              autoOpenNewChat: autoOpenNewChat,
            ),
            beginOffset: const Offset(0.05, 0),
          );
        },
      ),
      GoRoute(
        path: '/companion/:characterId',
        name: 'companion',
        pageBuilder: (context, state) {
          final characterId = state.pathParameters['characterId'] ?? '';
          return _smoothSlidePage(
            key: state.pageKey,
            child: CompanionChatScreen(characterId: characterId),
            beginOffset: const Offset(0.05, 0),
          );
        },
      ),
      GoRoute(
        path: '/companion-group/:groupId',
        name: 'companionGroup',
        pageBuilder: (context, state) {
          final groupId = state.pathParameters['groupId'] ?? '';
          return _smoothSlidePage(
            key: state.pageKey,
            child: CompanionGroupChatScreen(groupId: groupId),
            beginOffset: const Offset(0.05, 0),
          );
        },
      ),
      GoRoute(
        path: '/moments',
        name: 'moments',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const MomentsScreen(),
        ),
      ),
      GoRoute(
        path: '/companion/:characterId/call',
        name: 'companionCall',
        pageBuilder: (context, state) {
          final characterId = state.pathParameters['characterId'] ?? '';
          return _smoothSlidePage(
            key: state.pageKey,
            child: VoiceCallScreen(characterId: characterId),
            beginOffset: const Offset(0, 0.06),
          );
        },
      ),
      GoRoute(
        path: '/mystery',
        name: 'mystery',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const MysteryTheaterScreen(),
        ),
      ),
      GoRoute(
        path: '/fun-hub',
        name: 'funHub',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const FunHubScreen(),
        ),
      ),
      GoRoute(
        path: '/mini-games',
        name: 'miniGames',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const MiniGamesScreen(),
        ),
      ),
      GoRoute(
        path: '/arena',
        name: 'arena',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const CrossoverArenaScreen(),
        ),
      ),
      GoRoute(
        path: '/letters',
        name: 'letters',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const SlowLettersScreen(),
        ),
      ),
      GoRoute(
        path: '/memories',
        name: 'memories',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const MemoriesAndAchievementsScreen(),
        ),
      ),
      GoRoute(
        path: '/focus',
        name: 'focus',
        pageBuilder: (context, state) => _smoothSlidePage(
          key: state.pageKey,
          child: const FocusStudyRoomScreen(),
        ),
      ),
    ],
  );
});
