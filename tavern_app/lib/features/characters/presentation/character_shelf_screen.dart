import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/ios_pwa_install_guide.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../chat/presentation/widgets/stage_micro_fx.dart';
import '../../companion/presentation/companion_controller.dart';
import '../../companion/presentation/companion_list_view.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/theme_garb_store_view.dart';
import '../../worldbook/presentation/worldbook_library_view.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';
import '../domain/character_card_exporter.dart';
import '../domain/portrait_media.dart';
import 'desktop_tavern_shell.dart';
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
  int _activeTabIndex = 0; // 0: 酒馆书架, 1: 世界书库, 2: 个性装扮, 3: 伴侣好友
  final Set<int> _mountedTabs = <int>{0};
  String _selectedTag = '全部';
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  void _selectTab(int idx) {
    setState(() {
      _activeTabIndex = idx;
      _mountedTabs.add(idx);
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _showCharacterActions(CharacterCardModel card) {
    final tokens = context.tavernTokens;
    showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 460,
      desktopMaxHeightFactor: 0.86,
      builder: (sheetCtx) {
        final isCompactSheet = !isTabletOrDesktopLayout(sheetCtx);
        final media = MediaQuery.of(sheetCtx);
        final maxSheetHeight = (media.size.height - media.viewPadding.top) * 0.86;
        final bottomInset =
            media.padding.bottom > 0 ? media.padding.bottom : media.viewPadding.bottom;

        return Material(
          key: const Key('character_actions_sheet'),
          color: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: isCompactSheet
                ? const BorderRadius.vertical(top: Radius.circular(22))
                : BorderRadius.circular(22),
            side: BorderSide(color: tokens.glassBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: maxSheetHeight.clamp(280.0, 760.0),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isCompactSheet)
                  Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(top: 10, bottom: 2),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.35),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    18,
                    isCompactSheet ? 8 : 14,
                    10,
                    6,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              card.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              card.isCustom ? '已导入 / 自建角色书' : '官方自带角色书',
                              style: TextStyle(
                                fontSize: 11.8,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(sheetCtx),
                        icon: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: tokens.glassBorder),
                Flexible(
                  child: SingleChildScrollView(
                    key: const Key('character_actions_scroll_view'),
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          dense: true,
                          visualDensity: const VisualDensity(vertical: -1),
                          leading: const Icon(
                            Icons.add_comment_outlined,
                            color: Color(0xFF10B981),
                          ),
                          title: const Text('开启新聊天（同一张卡重开）'),
                          subtitle: const Text('自动归档当前对话至历史世界线，从开场白开启全新故事'),
                          onTap: () {
                            Navigator.pop(sheetCtx);
                            context.push(
                              '/chat/${Uri.encodeComponent(card.id)}?newChat=1',
                            );
                          },
                        ),
                        ListTile(
                          dense: true,
                          visualDensity: const VisualDensity(vertical: -1),
                          leading: const Icon(
                            Icons.favorite_rounded,
                            color: Color(0xFFFB7299),
                          ),
                          title: const Text('加为日常伴侣 / 去日常私聊'),
                          subtitle: const Text('微信式短句日常互动，自动保留并同步酒馆剧情记忆'),
                          onTap: () async {
                            Navigator.pop(sheetCtx);
                            await ref
                                .read(companionDirectoryProvider.notifier)
                                .addFriend(card);
                            if (!mounted) return;
                            context.push('/companion/${card.id}');
                          },
                        ),
                        ListTile(
                          dense: true,
                          visualDensity: const VisualDensity(vertical: -1),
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
                                initialScope:
                                    CustomBackgroundScope.characterChat,
                              );
                            }
                          },
                        ),
                        if (card.isCustom)
                          ListTile(
                            dense: true,
                            visualDensity: const VisualDensity(vertical: -1),
                            leading: Icon(
                              Icons.edit_note_rounded,
                              color: tokens.accent,
                            ),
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
                              dense: true,
                              visualDensity: const VisualDensity(vertical: -1),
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
                        if (!card.isCustom)
                          ListTile(
                            dense: true,
                            visualDensity: const VisualDensity(vertical: -1),
                            leading: const Icon(Icons.file_download_outlined),
                            title: const Text('导出标准 PNG 角色卡'),
                            subtitle: const Text(
                              '封装 SillyTavern V2 元数据，可直接分享或二次导入',
                            ),
                            onTap: () async {
                              Navigator.pop(sheetCtx);
                              try {
                                final saved = await CharacterCardPngExporter
                                    .exportCharacterCardPng(card);
                                if (!mounted) return;
                                if (saved != null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('已导出 PNG 角色卡：$saved'),
                                    ),
                                  );
                                }
                              } catch (error) {
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('导出失败：$error')),
                                );
                              }
                            },
                          ),
                      ],
                    ),
                  ),
                ),
                // 底部常驻危险操作区：独立固定在滚动列表下方并避开手机手势/导航栏，杜绝小屏溢出或被系统底栏遮挡
                Divider(height: 1, color: tokens.glassBorder),
                Padding(
                  padding: EdgeInsets.only(bottom: bottomInset + 8, top: 2),
                  child: ListTile(
                    key: const Key('character_action_delete_btn'),
                    dense: true,
                    leading: const Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.redAccent,
                    ),
                    title: Text(
                      card.isCustom ? '删除角色书' : '从我的书架移除',
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontWeight: FontWeight.w700,
                      ),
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
                ),
              ],
            ),
          ),
        );
      },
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
    // 电脑桌面端（宽屏 >= 960）进入华丽剧场版控制台；手机端（含手机打开网页端与 Android App）默认加载 App 移动端布局
    if (isDesktopTavernLayout(context)) {
      return DesktopTavernShell(
        activeTabIndex: _activeTabIndex,
        onSelectTab: _selectTab,
        onShowCharacterActions: _showCharacterActions,
      );
    }

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final currentUser = ref.watch(authControllerProvider).user;
    final isTablet = isTabletTavernLayout(context);
    final hPad = isTablet ? 22.0 : 16.0;

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      drawer: QqProfileSideDrawer(
        onSelectHomeTab: _selectTab,
      ),
      bottomNavigationBar: _ThemedBottomNavBar(
        currentIndex: _activeTabIndex,
        blur: prefs.glassBlur,
        onTap: (idx) {
          if (idx == _activeTabIndex) return;
          HapticFeedback.selectionClick();
          _selectTab(idx);
        },
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 首页背景层（支持用户自定义静态/动态/Live2D全屏背景，或默认 1080P 全屏高清二次元主题壁纸与8系特效）
          _HomeSpecializedBackdrop(
            preset: prefs.preset,
            customBackgroundUrl: prefs.customHomeBackgroundUrl,
            customBackgroundMeta: prefs.backgroundMetaByKey['home'],
            dimOpacity: prefs.backdropDim,
            effectLevel: prefs.effectLevel,
            enableBreathing: prefs.portraitBreathing,
          ),

          // 2. 主内容区（固定 QQ+B站融合顶栏 + 当前选中 Tab 视图）
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                // 顶栏：左侧带装扮挂件的头像 + 昵称/在线状态 + 右侧 B站风装扮编号铭牌
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 8),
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
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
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
                                                    fontSize: 12.2,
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
                          ),
                          const SizedBox(width: 8),
                          // 点击编号铭牌直接进入「装扮」中心
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: TavernPressScale(
                              pressedScale: 0.95,
                              child: GestureDetector(
                                onTap: () => _selectTab(2),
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
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // 仅在 iOS 浏览器（尚未添加到主屏幕）时展示轻量安装引导条
                const IosPwaInstallBanner(),

                // 子页面按需懒挂载：进入首页时绝不提前后台挂载「世界书库」与「装扮中心」22 套皮肤大图/视频，
                // 手机网页端切离副 Tab 后自动释放离屏重资源，彻底消除首帧内存暴涨崩溃
                if (_activeTabIndex == 0)
                  Builder(
                    builder: (_) {
                      final shelfChars = ref.watch(characterListProvider);
                      return RealtimeEasterEggSlot(
                        fallbackCharacterId:
                            shelfChars.isNotEmpty ? shelfChars.first.id : null,
                        fallbackCharacterName: shelfChars.isNotEmpty
                            ? shelfChars.first.name
                            : null,
                        fallbackPortraitUrl: shelfChars.isNotEmpty
                            ? shelfChars.first.portraitAssetOrUrl
                            : null,
                        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                      );
                    },
                  ),
                Expanded(
                  child: Builder(
                    builder: (tabCtx) {
                      final mobileWeb = isMobileWebViewport(tabCtx);
                      final showWorldbook = mobileWeb
                          ? _activeTabIndex == 1
                          : _mountedTabs.contains(1);
                      final showGarb = mobileWeb
                          ? _activeTabIndex == 2
                          : _mountedTabs.contains(2);
                      final showCompanion = mobileWeb
                          ? _activeTabIndex == 3
                          : _mountedTabs.contains(3);
                      return IndexedStack(
                        index: _activeTabIndex,
                        children: [
                          _TabKeepAliveSlot(
                            active: _activeTabIndex == 0,
                            child: _buildShelfTabBody(context, prefs),
                          ),
                          if (showWorldbook)
                            _TabKeepAliveSlot(
                              active: _activeTabIndex == 1,
                              child: const WorldbookLibraryView(),
                            )
                          else
                            const SizedBox.shrink(),
                          if (showGarb)
                            _TabKeepAliveSlot(
                              active: _activeTabIndex == 2,
                              child: const ThemeGarbStoreView(),
                            )
                          else
                            const SizedBox.shrink(),
                          if (showCompanion)
                            _TabKeepAliveSlot(
                              active: _activeTabIndex == 3,
                              child: const CompanionListView(),
                            )
                          else
                            const SizedBox.shrink(),
                        ],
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

    final isTablet = isTabletTavernLayout(context);
    final hPad = isTablet ? 22.0 : 18.0;

    return CustomScrollView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      cacheExtent: isMobileWebViewport(context) ? 240 : 640,
      slivers: [
        // 搜索框
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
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
                      Tooltip(
                        message: '清空搜索',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                Icons.cancel_rounded,
                                size: 16,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ),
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
              padding: EdgeInsets.symmetric(horizontal: hPad),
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
        else if (isTablet)
          SliverLayoutBuilder(
            builder: (ctx, sliverConstraints) {
              final availW =
                  (sliverConstraints.crossAxisExtent - hPad * 2).clamp(0.0, 2400.0);
              final cols = TavernAdaptiveMetrics.shelfGridColumns(
                availW,
                targetCardWidth: 280.0,
                minColumns: 2,
                maxColumns: 3,
              );
              final cardHeight = TavernAdaptiveMetrics.shelfCardHeight(
                availW,
                columns: cols,
                spacing: 16.0,
              );
              return SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                sliver: SliverGrid(
                  key: const Key('tablet_character_grid'),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    mainAxisExtent: cardHeight,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final character = filtered[index];
                      return _CharacterPortraitCard(
                        character: character,
                        blur: prefs.glassBlur,
                        height: cardHeight,
                        onTap: () => context.push('/chat/${character.id}'),
                        onLongPress: () => _showCharacterActions(character),
                        onMoreTap: () => _showCharacterActions(character),
                      );
                    },
                    childCount: filtered.length,
                    addAutomaticKeepAlives: false,
                  ),
                ),
              );
            },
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
/// 全屏展示当前装扮的 1080P 高清二次元壁纸 / 动态头图（静态图支持 2.5D 微呼吸），
/// 叠加柔和三段可读性琉璃羽化、主题色微光晕染与 8 系电影级动态氛围特效。
class _HomeSpecializedBackdrop extends StatelessWidget {
  const _HomeSpecializedBackdrop({
    required this.preset,
    this.customBackgroundUrl,
    this.customBackgroundMeta,
    this.dimOpacity = 0.48,
    this.effectLevel = AmbientEffectLevel.standard,
    this.enableBreathing = true,
  });

  final TavernThemePreset preset;
  final String? customBackgroundUrl;
  final Map<String, dynamic>? customBackgroundMeta;
  final double dimOpacity;
  final AmbientEffectLevel effectLevel;
  final bool enableBreathing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final mobileWeb = isMobileWebViewport(context);
    final decodeW = recommendedBackdropDecodeWidth(context);
    final allowStageVideo =
        isSafeForInlineWebVideo(context, isPrimaryStage: true);

    final cleanCustom = customBackgroundUrl?.trim();
    if (cleanCustom != null && cleanCustom.isNotEmpty) {
      final meta = (customBackgroundMeta != null &&
              customBackgroundMeta!.isNotEmpty)
          ? PortraitMediaMeta.fromJson(customBackgroundMeta)
          : PortraitMediaMeta(mediaUrl: cleanCustom);
      final customType = PortraitMediaTypeExt.inferFromUrl(cleanCustom);
      final actuallyDynamic = customType == PortraitMediaType.animatedImage ||
          (customType.isDynamic && allowStageVideo);
      final shouldBreathe = enableBreathing && !actuallyDynamic;
      final veilBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
      final topAlpha = tokens.isDark
          ? (dimOpacity + 0.06).clamp(0.14, 0.86)
          : (dimOpacity * 0.78).clamp(0.16, 0.82);
      final bottomAlpha = tokens.isDark
          ? (dimOpacity + 0.22).clamp(0.24, 0.94)
          : (dimOpacity + 0.14).clamp(0.28, 0.90);

      Widget customImg = TavernPortraitImage(
        source: cleanCustom,
        portraitMeta: meta,
        enableVideo: allowStageVideo,
        enableLive2d: allowStageVideo,
        interactive: false,
        maxDecodeWidth: decodeW,
        alignment: Alignment.center,
        fit: BoxFit.cover,
      );
      if (shouldBreathe) {
        customImg = LivingPortraitMotion(
          enabled: true,
          maxScale: 1.028,
          maxOffsetY: 3.0,
          child: customImg,
        );
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: customImg),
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
          if (preset.ambientEffect != ThemeAmbientEffectType.none &&
              effectLevel != AmbientEffectLevel.minimal)
            ThemeAmbientOverlay(
              effectType: preset.ambientEffect,
              primaryColor: tokens.accent,
              secondaryColor: tokens.secondaryAccent,
              particleCount: mobileWeb ? 10 : 16,
              isDark: tokens.isDark,
              level: effectLevel,
            ),
        ],
      );
    }

    if (!tokens.hasHomeHeroBanner) {
      return ColoredBox(color: tokens.scaffoldBg);
    }

    final wallpaperPath = preset.wallpaperAsset;
    final wallType = PortraitMediaTypeExt.inferFromUrl(wallpaperPath);
    final actuallyDynamicWall = wallType == PortraitMediaType.animatedImage ||
        (wallType.isDynamic && allowStageVideo);
    final shouldBreathe = enableBreathing && !actuallyDynamicWall;

    Widget wallWidget = TavernPortraitImage(
      source: wallpaperPath,
      enableVideo: allowStageVideo,
      enableLive2d: allowStageVideo,
      interactive: false,
      maxDecodeWidth: decodeW,
      alignment: preset.wallpaperAlignment,
      fit: BoxFit.cover,
    );
    if (shouldBreathe) {
      wallWidget = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.028,
        maxOffsetY: 3.2,
        child: wallWidget,
      );
    }

    // 精心调校的全屏壁纸可见度：顶部清透展现高清壁纸细节，中下部柔和护眼并确保卡片高对比
    final topVeil = tokens.isDark ? 0.34 : 0.42;
    final midVeil = tokens.isDark ? 0.60 : 0.72;
    final lowVeil = tokens.isDark ? 0.80 : 0.86;
    final endVeil = tokens.isDark ? 0.90 : 0.92;

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 全屏底色防闪白
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: tokens.homePatternColors,
            ),
          ),
        ),

        // 2. 全屏 1080P 高清二次元壁纸 / 动态头图（带 2.5D 微呼吸）
        RepaintBoundary(child: wallWidget),

        // 3. 细腻四段琉璃可读性渐隐遮罩（既看清整张高清壁纸意境，又不干扰书架与列表阅读）
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.34, 0.72, 1.0],
                colors: [
                  tokens.scaffoldBg.withOpacityCompat(topVeil),
                  tokens.scaffoldBg.withOpacityCompat(midVeil),
                  tokens.scaffoldBg.withOpacityCompat(lowVeil),
                  tokens.scaffoldBg.withOpacityCompat(endVeil),
                ],
              ),
            ),
          ),
        ),

        // 4. 对角二次元主题柔光光晕（赋予页面轻盈层次感）
        Positioned(
          right: -60,
          bottom: 70,
          child: IgnorePointer(
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    tokens.accent.withOpacityCompat(tokens.isDark ? 0.20 : 0.14),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: -70,
          top: 90,
          child: IgnorePointer(
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    tokens.secondaryAccent
                        .withOpacityCompat(tokens.isDark ? 0.14 : 0.11),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),

        // 5. 8 系主题专属电影级动态氛围特效层
        if (preset.ambientEffect != ThemeAmbientEffectType.none &&
            effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: preset.ambientEffect,
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            particleCount: mobileWeb ? 12 : 22,
            isDark: tokens.isDark,
            level: effectLevel,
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
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: 58,
              maxWidth: isTabletTavernLayout(context) ? 580 : double.infinity,
            ),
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
                    key: const Key('mobile_bottom_nav_companion'),
                    icon: Icons.chat_bubble_outline_rounded,
                    activeIcon: Icons.chat_bubble_rounded,
                    label: '伴侣',
                    selected: currentIndex == 3,
                    accent: tokens.accent,
                    onTap: () => onTap(3),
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
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    super.key,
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
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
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
                  fontSize: 12.2,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: color,
                ),
              ),
            ],
          ),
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
    this.height = 258,
    this.onLongPress,
    this.onMoreTap,
  });

  final CharacterCardModel character;
  final double blur;
  final double height;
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
            height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: character.accentColor.withOpacityCompat(0.52),
            width: 1.25,
          ),
          boxShadow: [
            BoxShadow(
              color: (tokens.isDark ? Colors.black : character.accentColor)
                  .withOpacityCompat(tokens.isDark ? 0.42 : 0.20),
              blurRadius: 24,
              spreadRadius: -2,
              offset: const Offset(0, 11),
            ),
            BoxShadow(
              color: character.accentColor
                  .withOpacityCompat(tokens.isDark ? 0.14 : 0.10),
              blurRadius: 12,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            TavernPortraitImage(
              source: character.verticalPortraitSource ??
                  character.portraitAssetOrUrl ??
                  TavernPortraitImage.seraphinaPortrait,
              portraitType: character.effectivePortraitType,
              portraitMeta: character.verticalPortraitMeta,
              fallbackPosterSource: character.avatarPortraitSource,
              enableVideo:
                  isSafeForInlineWebVideo(context, isPrimaryStage: false),
              enableLive2d: false,
              maxDecodeWidth: recommendedCardDecodeWidth(context),
              alignment: const Alignment(0, -0.45),
              fallbackColors: character.themeColors,
            ),
            // 电影级顶部星光轮廓柔光 + 底部渐隐遮罩（突出角色面部与发丝锐度）
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.36, 0.72, 1.0],
                    colors: [
                      Colors.black.withOpacityCompat(0.14),
                      Colors.transparent,
                      Colors.black.withOpacityCompat(0.42),
                      Colors.black.withOpacityCompat(0.82),
                    ],
                  ),
                ),
              ),
            ),
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.85, -0.9),
                    radius: 1.0,
                    colors: [
                      character.accentColor.withOpacityCompat(0.16),
                      Colors.transparent,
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
                                      fontSize: 12.2,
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
                                fontSize: 11.6,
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
                                fontSize: 12.2,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (onMoreTap != null) ...[
                        const SizedBox(width: 6),
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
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
