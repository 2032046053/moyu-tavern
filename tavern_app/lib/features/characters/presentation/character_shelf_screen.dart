import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/ios_pwa_install_guide.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/theme_garb_store_view.dart';
import '../../worldbook/presentation/worldbook_library_view.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';
import '../domain/portrait_media.dart';
import 'widgets/portrait_import_sheet.dart';
import 'widgets/qq_profile_drawer.dart';

/// 首页主容器（B站风二次元特化背景头图 + QQ左上角挂件头像 + 底部「酒馆 / 世界书库 / 装扮」三栏导航）
class CharacterShelfScreen extends ConsumerStatefulWidget {
  const CharacterShelfScreen({super.key});

  @override
  ConsumerState<CharacterShelfScreen> createState() =>
      _CharacterShelfScreenState();
}

class _CharacterShelfScreenState extends ConsumerState<CharacterShelfScreen> {
  int _activeTabIndex = 0; // 0: 酒馆书架, 1: 世界书库, 2: 个性装扮
  String _selectedTag = '全部';
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _showCharacterActions(CharacterCardModel card) {
    final tokens = context.tavernTokens;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => Container(
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        card.name,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Text(
                      card.isCustom ? '已导入 / 自建角色书' : '官方自带角色书',
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 12),
              ListTile(
                leading: Icon(
                  Icons.auto_awesome_motion_rounded,
                  color: tokens.accent,
                ),
                title: const Text('导入动态立绘 / Live2D'),
                subtitle: Text(
                  card.isCustom
                      ? '支持循环 WebP / GIF / MP4 与真 Live2D（.moc3）模型'
                      : '为该角色的聊天背景配置循环 WebP / GIF / MP4 或 Live2D',
                ),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  if (card.isCustom) {
                    final imported = await showPortraitImportSheet(
                      context,
                      initialUrl: card.portraitAssetOrUrl,
                      initialType: card.effectivePortraitType,
                      initialMeta: card.portraitMeta,
                      title: '为「${card.name}」导入动态立绘 / Live2D',
                    );
                    if (imported == null || !mounted) return;
                    try {
                      await ref
                          .read(characterListProvider.notifier)
                          .updateCharacterPortrait(
                            card.id,
                            portraitUrl: imported.portraitUrl,
                            portraitType: imported.portraitType,
                            portraitMeta: imported.portraitMeta,
                          );
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('已更新「${card.name}」的动态立绘'),
                        ),
                      );
                    } catch (error) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('保存立绘失败：$error')),
                      );
                    }
                  } else {
                    await showCustomBackgroundSheet(
                      context,
                      characterId: card.id,
                      characterName: card.name,
                      initialScope: CustomBackgroundScope.characterChat,
                    );
                  }
                },
              ),
              if (card.isCustom)
                ListTile(
                  leading: Icon(Icons.edit_note_rounded, color: tokens.accent),
                  title: const Text('二次编辑角色书'),
                  subtitle: const Text('修改名称、立绘、性格设定、开场白与标签'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    context.push('/create-tavern?edit=${card.id}');
                  },
                ),
              if (card.isCustom)
                for (final format in ['json', 'png'])
                  ListTile(
                    leading: const Icon(Icons.file_download_outlined),
                    title: Text('导出 ${format.toUpperCase()} 角色卡'),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      try {
                        final bytes = await TavernApiClient.instance
                            .exportCharacterCard(card.id, format);
                        await FilePicker.platform.saveFile(
                          fileName: 'character-${card.id}.$format',
                          bytes: bytes,
                        );
                      } catch (error) {
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('导出失败：$error')),
                        );
                      }
                    },
                  ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: Colors.redAccent,
                ),
                title: Text(
                  card.isCustom ? '删除角色书' : '从我的书架移除',
                  style: const TextStyle(color: Colors.redAccent),
                ),
                subtitle: Text(
                  card.isCustom
                      ? '彻底移除该角色书及关联会话记录'
                      : '仅从当前账号书架移除该官方预设角色',
                ),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _confirmRemoveCharacter(card);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  void _confirmRemoveCharacter(CharacterCardModel card) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(card.isCustom ? '删除角色书' : '移除官方角色书'),
        content: Text(
          card.isCustom
              ? '确定要从书架删除「${card.name}」吗？'
              : '确定要将官方预设角色「${card.name}」从你的书架移除吗？',
        ),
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
            child: Text(card.isCustom ? '删除' : '移除'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final currentUser = ref.watch(authControllerProvider).user;

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      drawer: QqProfileSideDrawer(
        onSelectHomeTab: (tabIdx) => setState(() => _activeTabIndex = tabIdx),
      ),
      bottomNavigationBar: _ThemedBottomNavBar(
        currentIndex: _activeTabIndex,
        blur: prefs.glassBlur,
        onTap: (idx) {
          if (idx == _activeTabIndex) return;
          HapticFeedback.selectionClick();
          setState(() => _activeTabIndex = idx);
        },
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 首页背景层（支持用户自定义静态/动态/Live2D全屏背景，或默认二次元装扮特化横幅与底纹）
          _HomeSpecializedBackdrop(
            preset: prefs.preset,
            customBackgroundUrl: prefs.customHomeBackgroundUrl,
            customBackgroundMeta: prefs.backgroundMetaByKey['home'],
            dimOpacity: prefs.backdropDim,
          ),

          // 2. 主内容区（固定 QQ+B站融合顶栏 + 当前选中 Tab 视图）
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                // 顶栏：左侧带装扮挂件的头像 + 昵称/在线状态 + 右侧 B站风装扮编号铭牌
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  child: Builder(
                    builder: (scaffoldCtx) => GlassSurface(
                      blur: 14,
                      borderRadius: BorderRadius.circular(20),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: GestureDetector(
                              key: const Key('open_left_drawer_avatar'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () => Scaffold.of(scaffoldCtx).openDrawer(),
                              child: Row(
                                children: [
                                  TavernUserAvatar(
                                    source: currentUser?.avatarUrl,
                                    fallbackText: currentUser?.nickname ?? '旅',
                                    accentColor: tokens.accent,
                                    radius: 19,
                                    frameStyle: prefs.preset.frameStyle,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          currentUser?.nickname ?? '旅人',
                                          maxLines: 1,
                                          softWrap: false,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w800,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 1.5),
                                        Row(
                                          children: [
                                            const Icon(
                                              Icons.circle,
                                              size: 7,
                                              color: Color(0xFF4ADE80),
                                            ),
                                            const SizedBox(width: 4),
                                            Expanded(
                                              child: Text(
                                                currentUser?.statusText ??
                                                    '在线 · 墨屿酒馆',
                                                maxLines: 1,
                                                softWrap: false,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: tokens.secondaryText,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          // 点击编号铭牌直接进入「装扮」中心
                          GestureDetector(
                            onTap: () => setState(() => _activeTabIndex = 2),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 132),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: GarbSerialBadge(
                                  preset: prefs.preset,
                                  compact: true,
                                  mini: true,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // 仅在 iOS 浏览器（尚未添加到主屏幕）时展示轻量安装引导条
                const IosPwaInstallBanner(),

                // 子页面主体切换（保留各 Tab 滚动位置，并暂停离屏 Tab 的粒子/动图 Ticker 显著降低 GPU 与电量消耗）
                Expanded(
                  child: IndexedStack(
                    index: _activeTabIndex,
                    children: [
                      _TabKeepAliveSlot(
                        active: _activeTabIndex == 0,
                        child: _buildShelfTabBody(context, prefs),
                      ),
                      _TabKeepAliveSlot(
                        active: _activeTabIndex == 1,
                        child: const WorldbookLibraryView(),
                      ),
                      _TabKeepAliveSlot(
                        active: _activeTabIndex == 2,
                        child: const ThemeGarbStoreView(),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShelfTabBody(BuildContext context, UiPreferences prefs) {
    final tokens = context.tavernTokens;
    final characters = ref.watch(characterListProvider);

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

    return CustomScrollView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      cacheExtent: 640,
      slivers: [
        // 搜索框
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 10),
            child: GlassSurface(
              blur: 14,
              borderRadius: BorderRadius.circular(14),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                height: 39,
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
                        onChanged: (v) => setState(() => _searchQuery = v),
                        style: TextStyle(
                          fontSize: 13.5,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '搜索角色书、场景头衔或标签…',
                          hintStyle: TextStyle(
                            fontSize: 13,
                            color:
                                tokens.secondaryText.withOpacityCompat(0.75),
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

        // 标签横向筛选栏（与世界书库、装扮页共用统一圆角胶囊样式）
        SliverToBoxAdapter(
          child: SizedBox(
            height: 34,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: allTags.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final tag = allTags.elementAt(index);
                return TavernFilterPill(
                  label: tag,
                  selected: tag == _selectedTag,
                  onTap: () => setState(() => _selectedTag = tag),
                );
              },
            ),
          ),
        ),

        const SliverToBoxAdapter(child: SizedBox(height: 14)),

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
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
            sliver: SliverList.separated(
              addAutomaticKeepAlives: false,
              itemCount: filtered.length,
              separatorBuilder: (_, __) => const SizedBox(height: 18),
              itemBuilder: (context, index) {
                final character = filtered[index];
                return _CharacterPortraitCard(
                  character: character,
                  blur: prefs.glassBlur,
                  onTap: () => context.push('/chat/${character.id}'),
                  onLongPress: () => _showCharacterActions(character),
                  onMoreTap: () => _showCharacterActions(character),
                );
              },
            ),
          ),
      ],
    );
  }
}

/// 首页全方位二次元背景特化组件
/// 顶部展示当前装扮的高清二次元主题头图，向下平滑过渡到定制渐变底纹与柔光氛围球
class _HomeSpecializedBackdrop extends StatelessWidget {
  const _HomeSpecializedBackdrop({
    required this.preset,
    this.customBackgroundUrl,
    this.customBackgroundMeta,
    this.dimOpacity = 0.48,
  });

  final TavernThemePreset preset;
  final String? customBackgroundUrl;
  final Map<String, dynamic>? customBackgroundMeta;
  final double dimOpacity;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanCustom = customBackgroundUrl?.trim();
    if (cleanCustom != null && cleanCustom.isNotEmpty) {
      final meta = (customBackgroundMeta != null &&
              customBackgroundMeta!.isNotEmpty)
          ? PortraitMediaMeta.fromJson(customBackgroundMeta)
          : PortraitMediaMeta(mediaUrl: cleanCustom);
      final veilBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
      final topAlpha = tokens.isDark
          ? (dimOpacity + 0.08).clamp(0.15, 0.88)
          : (dimOpacity * 0.85).clamp(0.18, 0.84);
      final bottomAlpha = tokens.isDark
          ? (dimOpacity + 0.22).clamp(0.25, 0.94)
          : (dimOpacity + 0.14).clamp(0.28, 0.90);
      return Stack(
        fit: StackFit.expand,
        children: [
          TavernPortraitImage(
            source: cleanCustom,
            portraitMeta: meta,
            enableVideo: true,
            enableLive2d: true,
            interactive: false,
            maxDecodeWidth: 1280,
            alignment: Alignment.center,
            fit: BoxFit.cover,
          ),
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    veilBase.withOpacityCompat(topAlpha),
                    veilBase.withOpacityCompat(bottomAlpha),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (!tokens.hasHomeHeroBanner) {
      return ColoredBox(color: tokens.scaffoldBg);
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 全屏定制特化渐变底纹
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: tokens.homePatternColors,
            ),
          ),
        ),

        // 2. 顶部 265px 二次元装扮主题插画横幅（原生 opacity 避免 Opacity 离屏 saveLayer 开销）
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 265,
          child: RepaintBoundary(
            child: Stack(
              fit: StackFit.expand,
              children: [
                TavernPortraitImage(
                  source: preset.bannerAsset,
                  opacity: tokens.isDark ? 0.42 : 0.34,
                  enableVideo: true,
                  enableLive2d: true,
                  interactive: false,
                  alignment: const Alignment(0, -0.45),
                ),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.45, 1.0],
                        colors: [
                          tokens.scaffoldBg.withOpacityCompat(0.10),
                          tokens.scaffoldBg.withOpacityCompat(0.58),
                          tokens.scaffoldBg,
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // 3. 右下角微弱二次元主题色柔光氛围晕染
        Positioned(
          right: -60,
          bottom: 80,
          child: IgnorePointer(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    tokens.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.12),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),

        // 4. 主题专属动态氛围特效层（花瓣飘落 / 星尘鎏金 / 霜雪细雨 / 霓虹流光）
        ThemeAmbientOverlay(
          effectType: preset.ambientEffect,
          primaryColor: tokens.accent,
          secondaryColor: tokens.secondaryAccent,
          particleCount: 20,
          isDark: tokens.isDark,
        ),
      ],
    );
  }
}

class _ThemedBottomNavBar extends StatelessWidget {
  const _ThemedBottomNavBar({
    required this.currentIndex,
    required this.blur,
    required this.onTap,
  });

  final int currentIndex;
  final double blur;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GlassSurface(
      blur: blur + 4,
      color: tokens.surfaceElevated.withOpacityCompat(0.92),
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(22),
        topRight: Radius.circular(22),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 58),
          child: Row(
            children: [
              Expanded(
                child: _NavItem(
                  icon: Icons.local_bar_outlined,
                  activeIcon: Icons.local_bar_rounded,
                  label: '酒馆',
                  selected: currentIndex == 0,
                  accent: tokens.accent,
                  onTap: () => onTap(0),
                ),
              ),
              Expanded(
                child: _NavItem(
                  icon: Icons.auto_stories_outlined,
                  activeIcon: Icons.auto_stories_rounded,
                  label: '世界书库',
                  selected: currentIndex == 1,
                  accent: tokens.accent,
                  onTap: () => onTap(1),
                ),
              ),
              Expanded(
                child: _NavItem(
                  icon: Icons.style_outlined,
                  activeIcon: Icons.style_rounded,
                  label: '装扮',
                  selected: currentIndex == 2,
                  accent: tokens.accent,
                  onTap: () => onTap(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final color = selected ? accent : tokens.secondaryText;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3.5),
              decoration: BoxDecoration(
                color: selected
                    ? accent.withOpacityCompat(0.13)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Icon(selected ? activeIcon : icon, size: 21, color: color),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 高清二次元背景立绘角色海报卡
class _CharacterPortraitCard extends StatelessWidget {
  const _CharacterPortraitCard({
    required this.character,
    required this.blur,
    required this.onTap,
    this.onLongPress,
    this.onMoreTap,
  });

  final CharacterCardModel character;
  final double blur;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onMoreTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return RepaintBoundary(
      child: TavernPressScale(
        pressedScale: 0.982,
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            height: 248,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: character.accentColor.withOpacityCompat(0.45),
            width: 1.15,
          ),
          boxShadow: [
            BoxShadow(
              color: (tokens.isDark ? Colors.black : character.accentColor)
                  .withOpacityCompat(tokens.isDark ? 0.36 : 0.16),
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            TavernPortraitImage(
              source: character.portraitAssetOrUrl ??
                  TavernPortraitImage.seraphinaPortrait,
              portraitType: character.effectivePortraitType,
              portraitMeta: character.portraitMeta,
              enableVideo: true,
              enableLive2d: false,
              maxDecodeWidth: 760,
              alignment: const Alignment(0, -0.45),
              fallbackColors: character.themeColors,
            ),
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.42, 0.75, 1.0],
                    colors: [
                      Colors.black.withOpacityCompat(0.16),
                      Colors.transparent,
                      Colors.black.withOpacityCompat(0.45),
                      Colors.black.withOpacityCompat(0.78),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              top: 12,
              left: 12,
              right: 12,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final hasDynamicBadge = character.dynamicBadgeLabel != null;
                  final activeLabel = character.lastActiveLabel.trim();
                  // 手机窄屏且存在动态立绘角标时，隐藏与左侧语义重复的来源标签，确保右侧角标与“更多”按钮完整显示
                  final isRedundantLabel =
                      activeLabel == '云端自建' || activeLabel == '官方精选';
                  final showActiveLabel = activeLabel.isNotEmpty &&
                      (!hasDynamicBadge ||
                          (constraints.maxWidth >= 380 && !isRedundantLabel));
                  final maxDynamicBadgeWidth =
                      (constraints.maxWidth * 0.34).clamp(56.0, 112.0);
                  final maxActiveLabelWidth =
                      (constraints.maxWidth * 0.26).clamp(48.0, 88.0);

                  return Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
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
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    character.isCustom
                                        ? '自建 · 可编辑'
                                        : '官方 · 世界书 ${character.lorebookCount}',
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (hasDynamicBadge) ...[
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: maxDynamicBadgeWidth,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  character.accentColor.withOpacityCompat(0.84),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              character.dynamicBadgeLabel!,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (showActiveLabel) ...[
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: maxActiveLabelWidth,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacityCompat(0.42),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              activeLabel,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (onMoreTap != null) ...[
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: onMoreTap,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacityCompat(0.46),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withOpacityCompat(0.22),
                              ),
                            ),
                            child: const Icon(
                              Icons.more_horiz_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: GlassSurface(
                enableBlur: false,
                color: Colors.black.withOpacityCompat(0.60),
                borderColor: Colors.white.withOpacityCompat(0.24),
                borderRadius: BorderRadius.circular(18),
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          flex: 0,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 148),
                            child: Text(
                              character.name,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 17.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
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
                        const SizedBox(width: 4),
                        Icon(
                          Icons.arrow_forward_ios_rounded,
                          size: 13.5,
                          color: Colors.white.withOpacityCompat(0.82),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      character.tagline,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.4,
                        height: 1.38,
                        color: Colors.white.withOpacityCompat(0.90),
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
    );
  }
}

/// 首页底部 Tab 保活插槽：暂停离屏 Tab 的 Ticker 动画，同时在切换时提供轻盈淡入过渡
class _TabKeepAliveSlot extends StatelessWidget {
  const _TabKeepAliveSlot({
    required this.active,
    required this.child,
  });

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TickerMode(
      enabled: active,
      child: AnimatedOpacity(
        opacity: active ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: child,
      ),
    );
  }
}
