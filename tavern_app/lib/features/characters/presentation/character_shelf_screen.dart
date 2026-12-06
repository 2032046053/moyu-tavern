import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';
import 'widgets/qq_profile_drawer.dart';

/// 首页：QQ 式左上角头像个人栏 + 搜索框 + 高清背景立绘角色书架
/// 创建酒馆、设置、修改密码等功能已全部收纳至点击左上角头像弹出的左侧抽屉
class CharacterShelfScreen extends ConsumerStatefulWidget {
  const CharacterShelfScreen({super.key});

  @override
  ConsumerState<CharacterShelfScreen> createState() =>
      _CharacterShelfScreenState();
}

class _CharacterShelfScreenState extends ConsumerState<CharacterShelfScreen> {
  String _selectedTag = '全部';
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _confirmDeleteCustom(CharacterCardModel card) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('移除自建酒馆'),
        content: Text('确定要从书架移除「${card.name}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () {
              ref
                  .read(characterListProvider.notifier)
                  .deleteCustomTavern(card.id);
              Navigator.pop(dialogCtx);
            },
            child: const Text('移除'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final characters = ref.watch(characterListProvider);
    final currentUser = ref.watch(authControllerProvider).user;

    final allTags = <String>{'全部'};
    for (final c in characters) {
      allTags.addAll(c.tags);
    }
    if (!allTags.contains(_selectedTag)) {
      _selectedTag = '全部';
    }

    final query = _searchQuery.trim().toLowerCase();
    final filtered = characters.where((c) {
      final matchesTag = _selectedTag == '全部' || c.tags.contains(_selectedTag);
      if (!matchesTag) return false;
      if (query.isEmpty) return true;
      return c.name.toLowerCase().contains(query) ||
          c.title.toLowerCase().contains(query) ||
          c.tagline.toLowerCase().contains(query) ||
          c.tags.any((t) => t.toLowerCase().contains(query));
    }).toList();

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      drawer: const QqProfileSideDrawer(),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (tokens.usePortraitBackdrop)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.7, -0.78),
                  radius: 1.35,
                  colors: [
                    tokens.accent.withOpacityCompat(0.20),
                    tokens.scaffoldBg,
                  ],
                ),
              ),
            ),

          SafeArea(
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(),
              slivers: [
                // 1. QQ 风格顶栏：左侧圆形头像 + 昵称 + 在线绿点状态
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                    child: Builder(
                      builder: (scaffoldCtx) => Row(
                        children: [
                          GestureDetector(
                            key: const Key('open_left_drawer_avatar'),
                            onTap: () => Scaffold.of(scaffoldCtx).openDrawer(),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TavernUserAvatar(
                                  source: currentUser?.avatarUrl,
                                  fallbackText: currentUser?.nickname ?? '旅',
                                  accentColor: tokens.accent,
                                  radius: 21,
                                ),
                                const SizedBox(width: 11),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      currentUser?.nickname ?? '旅人',
                                      style: TextStyle(
                                        fontSize: 17.5,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.circle,
                                          size: 7.5,
                                          color: Color(0xFF4ADE80),
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          currentUser?.statusText ??
                                              '在线 · 墨屿酒馆',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          // 右上角轻量风格提示胶囊（点击也可打开侧边栏或切换风格）
                          GestureDetector(
                            onTap: () {
                              final values = TavernThemePreset.values;
                              final next = values[
                                  (values.indexOf(prefs.preset) + 1) %
                                      values.length];
                              ref
                                  .read(uiPreferencesProvider.notifier)
                                  .setPreset(next);
                            },
                            child: GlassSurface(
                              blur: 12,
                              borderRadius: BorderRadius.circular(999),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 13.5,
                                    color: tokens.accent,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    prefs.preset.label,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // 2. QQ 风格圆角搜索栏
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                    child: GlassSurface(
                      blur: 12,
                      borderRadius: BorderRadius.circular(14),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: SizedBox(
                        height: 40,
                        child: Row(
                          children: [
                            Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: tokens.secondaryText,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                onChanged: (v) =>
                                    setState(() => _searchQuery = v),
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: tokens.primaryText,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: '搜索角色书、场景头衔或标签…',
                                  hintStyle: TextStyle(
                                    fontSize: 13,
                                    color: tokens.secondaryText
                                        .withOpacityCompat(0.75),
                                  ),
                                  border: InputBorder.none,
                                ),
                              ),
                            ),
                            if (_searchQuery.isNotEmpty)
                              GestureDetector(
                                onTap: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchQuery = '');
                                },
                                child: Icon(
                                  Icons.cancel_rounded,
                                  size: 16,
                                  color: tokens.secondaryText,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // 3. 标签横向筛选栏
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 38,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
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
                              horizontal: 13,
                              vertical: 6,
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
                                fontSize: 12.5,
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

                const SliverToBoxAdapter(child: SizedBox(height: 14)),

                // 4. 高清背景立绘角色书架列表
                if (filtered.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 64),
                      child: Center(
                        child: Text(
                          '没有找到匹配的酒馆角色',
                          style: TextStyle(
                            fontSize: 14,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 32),
                    sliver: SliverList.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 18),
                      itemBuilder: (context, index) {
                        final character = filtered[index];
                        return _CharacterPortraitCard(
                          character: character,
                          blur: prefs.glassBlur,
                          onTap: () => context.push('/chat/${character.id}'),
                          onLongPress: character.isCustom
                              ? () => _confirmDeleteCustom(character)
                              : null,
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

/// 高清二次元背景立绘角色海报卡（彻底去除单字大水印，完整展现角色上半身立绘与神态）
class _CharacterPortraitCard extends StatelessWidget {
  const _CharacterPortraitCard({
    required this.character,
    required this.blur,
    required this.onTap,
    this.onLongPress,
  });

  final CharacterCardModel character;
  final double blur;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        height: 248,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: character.accentColor.withOpacityCompat(0.42),
            width: 1.05,
          ),
          boxShadow: [
            BoxShadow(
              color:
                  Colors.black.withOpacityCompat(tokens.isDark ? 0.36 : 0.14),
              blurRadius: 22,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. 全幅角色背景立绘（对齐人物面部与上半身视觉焦点）
            TavernPortraitImage(
              source: character.portraitAssetOrUrl ??
                  TavernPortraitImage.seraphinaPortrait,
              alignment: const Alignment(0, -0.45),
              fallbackColors: character.themeColors,
            ),

            // 2. 轻柔底部渐变暗角（上半部分完全通透以凸显高清立绘）
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.42, 0.75, 1.0],
                    colors: [
                      Colors.black.withOpacityCompat(0.18),
                      Colors.transparent,
                      Colors.black.withOpacityCompat(0.45),
                      Colors.black.withOpacityCompat(0.78),
                    ],
                  ),
                ),
              ),
            ),

            // 3. 顶部轻量胶囊标签（世界书条目 & 最近活跃）
            Positioned(
              top: 12,
              left: 14,
              right: 14,
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacityCompat(0.46),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withOpacityCompat(0.20),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          character.isCustom
                              ? Icons.auto_fix_high_rounded
                              : Icons.menu_book_rounded,
                          size: 12,
                          color: character.accentColor,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          character.isCustom
                              ? '自建酒馆 · 长按移除'
                              : '世界书 ${character.lorebookCount}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacityCompat(0.42),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      character.lastActiveLabel,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white70,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // 4. 底部半透明毛玻璃角色名片条
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: GlassSurface(
                blur: blur,
                color: Colors.black.withOpacityCompat(0.48),
                borderColor: Colors.white.withOpacityCompat(0.22),
                borderRadius: BorderRadius.circular(18),
                padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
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
                              fontWeight: FontWeight.w500,
                              color: character.accentColor,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.arrow_forward_ios_rounded,
                          size: 14,
                          color: Colors.white.withOpacityCompat(0.8),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      character.tagline,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.38,
                        color: Colors.white.withOpacityCompat(0.88),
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
