import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../play_modes/domain/play_mode_models.dart';
import '../domain/companion_models.dart';
import 'companion_controller.dart';
import 'companion_group_controller.dart';

/// 角色好友 / 伴侣通讯录视图（支持手机、平板与桌面端自适应呈现）
/// - 可将书架中任意已导入或官方角色卡添加为日常好友；
/// - 点击好友进入微信风日常私聊（跨模式自动保留酒馆剧情记忆）；
/// - 点击右侧快捷「进酒馆」随时推门切回正式酒馆剧情。
class CompanionListView extends ConsumerStatefulWidget {
  const CompanionListView({super.key});

  @override
  ConsumerState<CompanionListView> createState() => _CompanionListViewState();
}

class _CompanionListViewState extends ConsumerState<CompanionListView> {
  bool _manageMode = false;
  bool _checkingProactive = false;
  ProactiveGreetingModel? _proactiveBanner;
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkProactiveGreetings(force: false);
    });
  }

  Future<void> _checkProactiveGreetings({required bool force}) async {
    if (_checkingProactive) return;
    if (force) setState(() => _checkingProactive = true);
    final list = await PlayModesApiService.instance
        .checkProactiveGreetings(force: force);
    if (!mounted) return;
    if (list.isNotEmpty) {
      setState(() {
        _proactiveBanner = list.first;
        _checkingProactive = false;
      });
      await ref.read(companionDirectoryProvider.notifier).refresh();
    } else if (force) {
      setState(() => _checkingProactive = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先添加至少 1 位伴侣好友后再接收主动问候哦')),
      );
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openCreateGroupSheet(
    BuildContext context,
    List<CharacterCardModel> allCharacters,
  ) async {
    final tokens = context.tavernTokens;
    final selected = <String>{};
    final nameCtrl = TextEditingController();
    bool creating = false;

    final created = await showTavernAdaptiveModal<CompanionGroupModel>(
      context: context,
      desktopMaxWidth: 540,
      builder: (modalCtx) => StatefulBuilder(
        builder: (ctx, setModalState) => Material(
          color: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: tokens.glassBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
                  child: Row(
                    children: [
                      const Text('💬', style: TextStyle(fontSize: 20)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '发起角色手机群聊',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            Text(
                              '选择 2~5 位角色拉入同一个手机群聊 (${selected.length}/5)',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: creating ? null : () => Navigator.pop(modalCtx),
                        icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: tokens.glassBorder),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  child: TextField(
                    controller: nameCtrl,
                    style: TextStyle(color: tokens.primaryText, fontSize: 14),
                    decoration: InputDecoration(
                      hintText: '群聊名称（可选，留空自动生成）',
                      hintStyle: TextStyle(color: tokens.secondaryText, fontSize: 13),
                      filled: true,
                      fillColor: tokens.surfaceGlass,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: tokens.glassBorder),
                      ),
                      isDense: true,
                    ),
                  ),
                ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    itemCount: allCharacters.length,
                    itemBuilder: (_, idx) {
                      final c = allCharacters[idx];
                      final isSel = selected.contains(c.id);
                      return CheckboxListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        value: isSel,
                        onChanged: creating
                            ? null
                            : (checked) {
                                setModalState(() {
                                  if (checked == true) {
                                    if (selected.length < 5) selected.add(c.id);
                                  } else {
                                    selected.remove(c.id);
                                  }
                                });
                              },
                        secondary: TavernUserAvatar(
                          source: c.avatarMediaSource,
                          fallbackText: c.name,
                          accentColor: c.accentColor,
                          radius: 18,
                          enableDynamicMedia: false,
                          useDefaultUserAvatarFallback: false,
                        ),
                        title: Text(
                          c.name,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        subtitle: Text(
                          c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: creating || selected.length < 2
                          ? null
                          : () async {
                              setModalState(() => creating = true);
                              final chosen = allCharacters
                                  .where((c) => selected.contains(c.id))
                                  .toList();
                              final grp = await ref
                                  .read(companionGroupListProvider.notifier)
                                  .createGroup(
                                    name: nameCtrl.text,
                                    selectedCharacters: chosen,
                                  );
                              if (modalCtx.mounted) Navigator.pop(modalCtx, grp);
                            },
                      child: Text(
                        creating
                            ? '创建中…'
                            : selected.length < 2
                                ? '请至少选择 2 名角色'
                                : '创建群聊 (${selected.length}人)',
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    nameCtrl.dispose();
    if (created != null && context.mounted) {
      context.push('/companion-group/${created.id}');
    }
  }

  Future<void> _openAddFriendSheet(
    BuildContext context,
    List<CharacterCardModel> allCharacters,
    CompanionDirectoryState dirState,
  ) async {
    final tokens = context.tavernTokens;
    final available = allCharacters
        .where((c) => !dirState.isFriend(c.id))
        .toList();

    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 560,
      builder: (modalCtx) {
        return Container(
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: tokens.glassBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 12),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            tokens.accent.withOpacityCompat(0.22),
                            tokens.secondaryAccent.withOpacityCompat(0.18),
                          ],
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      alignment: Alignment.center,
                      child: const Text('💌', style: TextStyle(fontSize: 18)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '新的相遇 · 添加角色为好友',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          Text(
                            '导入的角色卡与官方角色均可加入日常好友，自动继承酒馆剧情记忆',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(modalCtx),
                      icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),
              if (available.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    children: [
                      const Text('✨', style: TextStyle(fontSize: 32)),
                      const SizedBox(height: 8),
                      Text(
                        '书架上的角色都已经在你的好友列表里啦',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '去角色工坊导入新角色卡，即可继续结识新伴侣',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        onPressed: () {
                          Navigator.pop(modalCtx);
                          context.push('/create-tavern?import=1');
                        },
                        icon: const Icon(Icons.upload_file_rounded, size: 17),
                        label: const Text('导入新角色卡'),
                      ),
                    ],
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(14),
                    itemCount: available.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final char = available[idx];
                      return Material(
                        color: tokens.surfaceGlass.withOpacityCompat(0.75),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: tokens.glassBorder),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () async {
                            HapticFeedback.selectionClick();
                            final added = await ref
                                .read(companionDirectoryProvider.notifier)
                                .addFriend(char);
                            if (modalCtx.mounted) {
                              Navigator.pop(modalCtx);
                            }
                            if (added != null && context.mounted) {
                              context.push('/companion/${char.id}');
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                _SquareCompanionAvatar(
                                  source: char.avatarMediaSource ??
                                      char.portraitAssetOrUrl,
                                  name: char.name,
                                  accentColor: char.accentColor,
                                  size: 48,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              char.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w700,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                          ),
                                          if (char.isCustom) ...[
                                            const SizedBox(width: 6),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 1.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: char.accentColor
                                                    .withOpacityCompat(0.16),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                '导入角色',
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: char.accentColor,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        char.title.isNotEmpty
                                            ? char.title
                                            : char.tagline,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton.tonal(
                                  style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                  ),
                                  onPressed: () async {
                                    HapticFeedback.selectionClick();
                                    final added = await ref
                                        .read(companionDirectoryProvider.notifier)
                                        .addFriend(char);
                                    if (modalCtx.mounted) {
                                      Navigator.pop(modalCtx);
                                    }
                                    if (added != null && context.mounted) {
                                      context.push('/companion/${char.id}');
                                    }
                                  },
                                  child: const Text('加好友'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final dirState = ref.watch(companionDirectoryProvider);
    final groupState = ref.watch(companionGroupListProvider);
    final allCharacters = ref.watch(characterListProvider);
    final isDesktop = isDesktopTavernLayout(context);
    final isTablet = isTabletTavernLayout(context);
    final hPad = isDesktop ? 24.0 : (isTablet ? 22.0 : 16.0);

    final q = _query.trim().toLowerCase();
    final filtered = dirState.companions.where((c) {
      if (q.isEmpty) return true;
      return c.displayName.toLowerCase().contains(q) ||
          c.characterName.toLowerCase().contains(q) ||
          c.lastMessagePreview.toLowerCase().contains(q) ||
          c.statusText.toLowerCase().contains(q);
    }).toList();

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: isDesktop ? 920 : (isTablet ? 740 : double.infinity),
        ),
        child: RefreshIndicator(
          onRefresh: () => ref.read(companionDirectoryProvider.notifier).refresh(),
          child: CustomScrollView(
            key: const Key('companion_directory_scroll'),
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              // 1. 顶部伴侣标题 + 统计 + 管理/添加操作栏（适配 360px 极窄手机屏零溢出）
              SliverToBoxAdapter(
                child: Builder(
                  builder: (headerCtx) {
                    final narrowPhone = MediaQuery.sizeOf(headerCtx).width < 410;
                    return Padding(
                      padding: EdgeInsets.fromLTRB(
                        hPad,
                        isDesktop ? 6 : 8,
                        hPad,
                        10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        '伴侣好友',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: isDesktop
                                              ? 22
                                              : (narrowPhone ? 18.5 : 20),
                                          fontWeight: FontWeight.w800,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: narrowPhone ? 7.5 : 9,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tokens.accent
                                            .withOpacityCompat(0.16),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        '${dirState.companions.length}',
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          fontWeight: FontWeight.w800,
                                          color: tokens.accent,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '日常轻松聊天 · 跨模式保留酒馆剧情记忆 · 随时推门进剧场',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.0,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(width: narrowPhone ? 5 : 8),
                          if (dirState.companions.isNotEmpty) ...[
                            OutlinedButton(
                              key: const Key('companion_manage_toggle_btn'),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                padding: EdgeInsets.symmetric(
                                  horizontal: narrowPhone ? 9 : 12,
                                  vertical: 8,
                                ),
                                side: BorderSide(color: tokens.glassBorder),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                              onPressed: () =>
                                  setState(() => _manageMode = !_manageMode),
                              child: Text(
                                _manageMode ? '完成' : '管理',
                                style: TextStyle(
                                  fontSize: narrowPhone ? 12.2 : 13.0,
                                ),
                              ),
                            ),
                            SizedBox(width: narrowPhone ? 5 : 8),
                          ],
                          if (allCharacters.length >= 2) ...[
                            IconButton(
                              key: const Key('companion_create_group_btn'),
                              tooltip: '发起群聊',
                              visualDensity: VisualDensity.compact,
                              constraints: BoxConstraints.tightFor(
                                width: narrowPhone ? 34 : 38,
                                height: narrowPhone ? 34 : 38,
                              ),
                              padding: EdgeInsets.zero,
                              style: IconButton.styleFrom(
                                backgroundColor: tokens.surfaceGlass,
                                side: BorderSide(color: tokens.glassBorder),
                              ),
                              onPressed: () =>
                                  _openCreateGroupSheet(context, allCharacters),
                              icon: Icon(
                                Icons.groups_rounded,
                                size: narrowPhone ? 18 : 19,
                                color: tokens.primaryText,
                              ),
                            ),
                            SizedBox(width: narrowPhone ? 5 : 6),
                          ],
                          FilledButton.icon(
                            key: const Key('companion_add_friend_btn'),
                            style: FilledButton.styleFrom(
                              backgroundColor: tokens.accent,
                              foregroundColor: Colors.white,
                              visualDensity: VisualDensity.compact,
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: EdgeInsets.symmetric(
                                horizontal: narrowPhone ? 10 : 13,
                                vertical: 9,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                            onPressed: () => _openAddFriendSheet(
                              context,
                              allCharacters,
                              dirState,
                            ),
                            icon: Icon(
                              Icons.person_add_alt_1_rounded,
                              size: narrowPhone ? 15 : 16,
                            ),
                            label: Text(
                              '加好友',
                              style: TextStyle(
                                fontSize: narrowPhone ? 12.2 : 13.0,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),

              // 1.2 沉浸社交与创新玩法快捷入口（墨屿朋友圈 + 单人 AI 剧本杀 + 按时段主动问候）
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Material(
                              color: tokens.surfaceGlass.withValues(alpha: 0.78),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                                side: BorderSide(
                                  color: tokens.accent.withValues(alpha: 0.36),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('companion_open_moments_card'),
                                onTap: () => context.push('/moments'),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      const Text('✨', style: TextStyle(fontSize: 20)),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '墨屿朋友圈',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w800,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                            Text(
                                              '好友动态 · 吃醋修罗场',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Material(
                              color: tokens.surfaceGlass.withValues(alpha: 0.78),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                                side: BorderSide(
                                  color: const Color(0xFFF59E0B)
                                      .withValues(alpha: 0.42),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('companion_open_mystery_card'),
                                onTap: () => context.push('/mystery'),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      const Text('🕵️', style: TextStyle(fontSize: 20)),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'AI 剧本杀',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w800,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                            Text(
                                              '小黑屋套话 · 搜证结案',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 36,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (final item in const [
                              ('🎮 游乐厅全览', '/fun-hub'),
                              ('🃏 微醺小游戏', '/mini-games'),
                              ('🎬 吃瓜大乱斗', '/arena'),
                              ('💌 慢递信箱', '/letters'),
                              ('📸 拍立得成就墙', '/memories'),
                              ('⏱️ 番茄自习室', '/focus'),
                            ]) ...[
                              ActionChip(
                                label: Text(
                                  item.$1,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                backgroundColor:
                                    tokens.surfaceGlass.withValues(alpha: 0.78),
                                side: BorderSide(color: tokens.glassBorder),
                                onPressed: () => context.push(item.$2),
                              ),
                              const SizedBox(width: 7),
                            ],
                          ],
                        ),
                      ),
                      if (_proactiveBanner != null) ...[
                        const SizedBox(height: 8),
                        Material(
                          color: _proactiveBanner!.accentColor
                              .withValues(alpha: 0.14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: _proactiveBanner!.accentColor
                                  .withValues(alpha: 0.45),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => context.push(
                              '/companion/${_proactiveBanner!.characterId}',
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              child: Row(
                                children: [
                                  const Text('💌', style: TextStyle(fontSize: 16)),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '【${_proactiveBanner!.slotLabel}问候】${_proactiveBanner!.characterName}：${_proactiveBanner!.content}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.2,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: _proactiveBanner!.accentColor,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ] else if (dirState.companions.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: _checkingProactive
                                ? null
                                : () => _checkProactiveGreetings(force: true),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                            ),
                            icon: _checkingProactive
                                ? const SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(
                                    Icons.mark_chat_unread_outlined,
                                    size: 15,
                                  ),
                            label: const Text(
                              '接收一条此刻伴侣主动问候',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // 1.5 角色手机群聊列表
              if (groupState.groups.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '角色手机群聊 (${groupState.groups.length})',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                        for (final grp in groupState.groups)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Material(
                              color: tokens.surfaceGlass.withOpacityCompat(0.75),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                                side: BorderSide(color: tokens.glassBorder),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () => context.push('/companion-group/${grp.id}'),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 20,
                                        backgroundColor: tokens.accent.withOpacityCompat(0.16),
                                        child: Text(
                                          grp.avatarEmoji,
                                          style: const TextStyle(fontSize: 18),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${grp.name} (${grp.members.length}人)',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w700,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              grp.lastMessagePreview,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.2,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Icon(
                                        Icons.chevron_right_rounded,
                                        color: tokens.secondaryText,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

              // 2. 搜索栏
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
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
                              onChanged: (v) => setState(() => _query = v),
                              style: TextStyle(
                                fontSize: 13.5,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                hintText: '搜索好友昵称、最近聊天内容…',
                                hintStyle: TextStyle(
                                  fontSize: 13,
                                  color: tokens.secondaryText
                                      .withOpacityCompat(0.75),
                                ),
                              ),
                            ),
                          ),
                          if (_query.isNotEmpty)
                            Tooltip(
                              message: '清空搜索',
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    _searchCtrl.clear();
                                    setState(() => _query = '');
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 17,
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

              // 3. 好友列表项（含搜索无结果空状态引导）
              if (filtered.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: hPad),
                  sliver: SliverList.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final friend = filtered[index];
                      return _CompanionFriendTile(
                        friend: friend,
                        manageMode: _manageMode,
                        onOpenDailyChat: () =>
                            context.push('/companion/${friend.characterId}'),
                        onEnterTavern: () =>
                            context.push('/chat/${friend.characterId}'),
                        onTogglePin: () => ref
                            .read(companionDirectoryProvider.notifier)
                            .togglePin(friend.characterId),
                        onRemove: () => ref
                            .read(companionDirectoryProvider.notifier)
                            .removeFriend(friend.characterId),
                      );
                    },
                  ),
                )
              else if (q.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 6),
                    child: GlassSurface(
                      blur: 12,
                      borderRadius: BorderRadius.circular(18),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 20,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.search_off_rounded,
                            size: 28,
                            color: tokens.secondaryText.withOpacityCompat(0.75),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '未找到匹配「$_query」的好友',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.8,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              side: BorderSide(color: tokens.glassBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 15),
                            label: const Text('清空搜索条件'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 4. 底部温馨「新的相遇」入口卡片（还原竞品图 2 同款）
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 32),
                  child: Material(
                    color: tokens.surfaceElevated.withOpacityCompat(
                      tokens.isDark ? 0.72 : 0.88,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: BorderSide(
                        color: tokens.accent.withOpacityCompat(0.28),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: const Key('companion_new_encounter_card'),
                      onTap: () => _openAddFriendSheet(
                        context,
                        allCharacters,
                        dirState,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 54,
                              height: 54,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    const Color(0xFFFFE4EC),
                                    tokens.accent.withOpacityCompat(0.28),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              alignment: Alignment.center,
                              child: const Text(
                                '💌',
                                style: TextStyle(fontSize: 28),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '新的相遇',
                                    style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '从角色书架挑选已导入或官方角色加为日常好友',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.4,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: tokens.secondaryText,
                            ),
                          ],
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
    );
  }
}

class _CompanionFriendTile extends StatelessWidget {
  const _CompanionFriendTile({
    required this.friend,
    required this.manageMode,
    required this.onOpenDailyChat,
    required this.onEnterTavern,
    required this.onTogglePin,
    required this.onRemove,
  });

  final CompanionFriendModel friend;
  final bool manageMode;
  final VoidCallback onOpenDailyChat;
  final VoidCallback onEnterTavern;
  final VoidCallback onTogglePin;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      key: Key('companion_friend_tile_${friend.characterId}'),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark ? 0.78 : 0.92,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: friend.isPinned
              ? friend.accentColor.withOpacityCompat(0.45)
              : tokens.glassBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpenDailyChat,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  _SquareCompanionAvatar(
                    source: friend.portraitUrl,
                    name: friend.displayName,
                    accentColor: friend.accentColor,
                    size: 56,
                  ),
                  if (friend.isPinned)
                    Positioned(
                      top: -4,
                      left: -4,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: friend.accentColor,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.push_pin_rounded,
                          size: 10,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Builder(
                  builder: (tileCtx) {
                    final compactTile =
                        MediaQuery.sizeOf(tileCtx).width < 430;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      friend.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: compactTile ? 14.8 : 15.5,
                                        fontWeight: FontWeight.w800,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    friend.moodEmoji,
                                    style: const TextStyle(fontSize: 12.8),
                                  ),
                                  if (!compactTile && !manageMode) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      '在一起 ${friend.daysTogether} 天',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        fontSize: 11.4,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              formatCompanionRelativeTime(friend.lastMessageAt),
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: 11.2,
                                color: tokens.secondaryText
                                    .withOpacityCompat(0.85),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                friend.lastMessagePreview.isNotEmpty
                                    ? friend.lastMessagePreview
                                    : friend.statusText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.8,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ),
                            if (!compactTile && friend.hasTavernMemory) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6.5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      friend.accentColor.withOpacityCompat(0.14),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '剧情记忆互通',
                                  style: TextStyle(
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w700,
                                    color: friend.accentColor,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (compactTile) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '在一起 ${friend.daysTogether} 天',
                                style: TextStyle(
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.secondaryText
                                      .withOpacityCompat(0.88),
                                ),
                              ),
                              if (friend.hasTavernMemory)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: friend.accentColor
                                        .withOpacityCompat(0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '剧情记忆互通',
                                    style: TextStyle(
                                      fontSize: 10.0,
                                      fontWeight: FontWeight.w700,
                                      color: friend.accentColor,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              if (manageMode) ...[
                IconButton(
                  tooltip: friend.isPinned ? '取消置顶' : '置顶好友',
                  visualDensity: VisualDensity.compact,
                  onPressed: onTogglePin,
                  icon: Icon(
                    friend.isPinned
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    size: 19,
                    color: friend.isPinned
                        ? friend.accentColor
                        : tokens.secondaryText,
                  ),
                ),
                IconButton(
                  tooltip: '移出好友列表（保留角色卡与酒馆剧情）',
                  visualDensity: VisualDensity.compact,
                  onPressed: onRemove,
                  icon: const Icon(
                    Icons.person_remove_outlined,
                    size: 19,
                    color: Colors.redAccent,
                  ),
                ),
              ] else
                Tooltip(
                  message: '推门进入酒馆剧情',
                  child: Material(
                    color: friend.accentColor.withOpacityCompat(0.14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: friend.accentColor.withOpacityCompat(0.35),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onEnterTavern,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 7,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.local_bar_rounded,
                              size: 15,
                              color: friend.accentColor,
                            ),
                            const SizedBox(height: 1),
                            Text(
                              '进剧情',
                              style: TextStyle(
                                fontSize: 10.2,
                                fontWeight: FontWeight.w700,
                                color: friend.accentColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SquareCompanionAvatar extends StatelessWidget {
  const _SquareCompanionAvatar({
    required this.source,
    required this.name,
    required this.accentColor,
    this.size = 54,
  });

  final String? source;
  final String name;
  final Color accentColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    final clean = source?.trim() ?? '';
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: SizedBox(
        width: size,
        height: size,
        child: clean.isNotEmpty
            ? TavernPortraitImage(
                source: clean,
                enableVideo: false,
                enableLive2d: false,
                interactive: false,
                maxDecodeWidth: 256,
                alignment: const Alignment(0, -0.3),
                fallbackColors: [accentColor, accentColor.withOpacityCompat(0.6)],
              )
            : Container(
                color: accentColor.withOpacityCompat(0.24),
                alignment: Alignment.center,
                child: Text(
                  name.isNotEmpty ? name.characters.first : '伴',
                  style: TextStyle(
                    fontSize: size * 0.42,
                    fontWeight: FontWeight.w800,
                    color: accentColor,
                  ),
                ),
              ),
      ),
    );
  }
}
