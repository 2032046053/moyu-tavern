import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../features/characters/presentation/character_shelf_screen.dart';
import '../../features/chat/presentation/chat_screen.dart';

final GoRouter appRouter = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(
      path: '/',
      name: 'shelf',
      builder: (context, state) => const CharacterShelfScreen(),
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
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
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
