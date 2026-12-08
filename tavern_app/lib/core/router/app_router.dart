import '../android_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/auth/presentation/auth_screen.dart';
import '../../features/characters/presentation/character_shelf_screen.dart';
import '../../features/characters/presentation/create_tavern_screen.dart';
import '../../features/chat/presentation/chat_screen.dart';
import '../../features/presets/presentation/preset_manager_screen.dart';
import '../../features/settings/presentation/app_settings_screen.dart';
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
        builder: (context, state) => const AppSettingsScreen(),
      ),
      GoRoute(
        path: '/guide',
        name: 'guide',
        builder: (context, state) => const NewPlayerGuideScreen(),
      ),
      GoRoute(
        path: '/wallet',
        name: 'wallet',
        builder: (context, state) => const WalletScreen(),
      ),
      GoRoute(
        path: '/presets',
        name: 'presets',
        builder: (context, state) {
          final charId = state.uri.queryParameters['characterId'];
          final presetId = state.uri.queryParameters['presetId'];
          return PresetManagerScreen(
            characterId: charId,
            initialPresetId: presetId,
          );
        },
      ),
      GoRoute(
        path: '/import-worldbook',
        name: 'import_worldbook',
        builder: (context, state) {
          final charId = state.uri.queryParameters['characterId'];
          return ImportWorldbookScreen(initialBindCharacterId: charId);
        },
      ),
      GoRoute(
        path: '/create-tavern',
        name: 'create_tavern',
        pageBuilder: (context, state) {
          final autoOpenImport =
              state.uri.queryParameters['import'] == '1';
          final editingCharId = state.uri.queryParameters['edit'];
          return CustomTransitionPage<void>(
            key: state.pageKey,
            child: CreateTavernScreen(
              autoOpenJsonImport: autoOpenImport,
              editingCharacterId: editingCharId,
            ),
            transitionDuration: const Duration(milliseconds: 260),
            transitionsBuilder:
                (context, animation, secondaryAnimation, child) {
              final curved = CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              );
              return FadeTransition(
                opacity: curved,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.06),
                    end: Offset.zero,
                  ).animate(curved),
                  child: child,
                ),
              );
            },
          );
        },
      ),
      GoRoute(
        path: '/chat/:characterId',
        name: 'chat',
        pageBuilder: (context, state) {
          final characterId = state.pathParameters['characterId'] ?? '';
          return CustomTransitionPage<void>(
            key: state.pageKey,
            child: ChatScreen(characterId: characterId),
            transitionDuration: const Duration(milliseconds: 260),
            transitionsBuilder:
                (context, animation, secondaryAnimation, child) {
              final curved = CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              );
              return FadeTransition(
                opacity: curved,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0.05, 0),
                    end: Offset.zero,
                  ).animate(curved),
                  child: child,
                ),
              );
            },
          );
        },
      ),
    ],
  );
});
