import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/tavern_theme.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';

/// 首页：二次元角色立绘卡片墙（支持风格一键切换与标签筛选）
class CharacterShelfScreen extends ConsumerStatefulWidget {
  const CharacterShelfScreen({super.key});

  @override
  ConsumerState<CharacterShelfScreen> createState() =>
      _CharacterShelfScreenState();
}

class _CharacterShelfScreenState extends ConsumerState<CharacterShelfScreen> {
  String _selectedTag = '全部';

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final characters = ref.watch(characterListProvider);

    final allTags = <String>{'全部'};
    for (final c in characters) {
      allTags.addAll(c.tags);
    }

    final filtered = _selectedTag == '全部'
        ? characters
        : characters.where((c) => c.tags.contains(_selectedTag)).toList();

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 首页柔和氛围渐变底色
          if (tokens.usePortraitBackdrop)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.7, -0.75),
                  radius: 1.35,
                  colors: [
                    tokens.accent.withOpacityCompat(0.24),
                    tokens.scaffoldBg,
                  ],
                ),
              ),
            ),

          SafeArea(
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(),
              slivers: [
                // 顶部标题与风格切换胶囊
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '墨屿酒馆',
                                style: TextStyle(
                                  fontSize: 26,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                  letterSpacing: 0.6,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Phase 0 · 立绘氛围与手势原型',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _ThemeCycleChip(
                          currentPreset: prefs.preset,
                          onTap: () {
                            final values = TavernThemePreset.values;
                            final next = values[
                                (values.indexOf(prefs.preset) + 1) %
                                    values.length];
                            ref
                                .read(uiPreferencesProvider.notifier)
                                .setPreset(next);
                          },
                        ),
                      ],
                    ),
                  ),
                ),

                // 标签横向筛选栏
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 44,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      scrollDirection: Axis.horizontal,
                      itemCount: allTags.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final tag = allTags.elementAt(index);
                        final isSelected = tag == _selectedTag;
                        return GestureDetector(
                          onTap: () => setState(() => _selectedTag = tag),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? tokens.accent.withOpacityCompat(0.24)
                                  : tokens.surfaceGlass,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: isSelected
                                    ? tokens.accent
                                    : tokens.glassBorder,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              tag,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: isSelected
                                    ? tokens.primaryText
                                    : tokens.secondaryText,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),

                const SliverToBoxAdapter(child: SizedBox(height: 16)),

                // 立绘氛围大卡片列表
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                  sliver: SliverList.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 18),
                    itemBuilder: (context, index) {
                      final character = filtered[index];
                      return _CharacterPosterCard(
                        character: character,
                        blur: prefs.glassBlur,
                        onTap: () => context.push('/chat/${character.id}'),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ThemeCycleChip extends StatelessWidget {
  const _ThemeCycleChip({
    required this.currentPreset,
    required this.onTap,
  });

  final TavernThemePreset currentPreset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GestureDetector(
      onTap: onTap,
      child: GlassSurface(
        blur: 14,
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_awesome_rounded,
              size: 15,
              color: tokens.accent,
            ),
            const SizedBox(width: 6),
            Text(
              currentPreset.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CharacterPosterCard extends StatelessWidget {
  const _CharacterPosterCard({
    required this.character,
    required this.blur,
    required this.onTap,
  });

  final CharacterCardModel character;
  final double blur;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 218,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: character.themeColors,
          ),
          border: Border.all(
            color: character.accentColor.withOpacityCompat(0.35),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacityCompat(tokens.isDark ? 0.32 : 0.12),
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 右上氛围光晕 + 角色立绘首字艺术水印
            Positioned(
              right: -18,
              top: -22,
              child: Container(
                width: 170,
                height: 170,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      character.accentColor.withOpacityCompat(0.38),
                      Colors.transparent,
                    ],
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  character.name.characters.first,
                  style: TextStyle(
                    fontSize: 82,
                    fontWeight: FontWeight.w200,
                    color: Colors.white.withOpacityCompat(0.18),
                  ),
                ),
              ),
            ),

            // 顶部元信息条（最近活跃 & 世界书条目数）
            Positioned(
              top: 14,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withOpacityCompat(0.16),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.menu_book_rounded,
                          size: 12,
                          color: character.accentColor,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '世界书 ${character.lorebookCount}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Text(
                    character.lastActiveLabel,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Colors.white60,
                    ),
                  ),
                ],
              ),
            ),

            // 底部半透明毛玻璃角色信息浮层
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: GlassSurface(
                blur: blur,
                color: Colors.black.withOpacityCompat(0.42),
                borderColor: Colors.white.withOpacityCompat(0.18),
                borderRadius: BorderRadius.circular(18),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(
                          character.name,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            character.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: character.accentColor,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.arrow_forward_ios_rounded,
                          size: 14,
                          color: Colors.white.withOpacityCompat(0.75),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      character.tagline,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: Colors.white.withOpacityCompat(0.84),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
