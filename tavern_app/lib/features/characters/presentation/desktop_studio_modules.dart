import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/platform/desktop_workspace_prefs.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_studio_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../domain/character.dart';

/// 桌面端舰桥左侧分组眉标（如 THEATER · 剧场 / STUDIO · 工坊 / SYSTEM · 账户）
class DesktopRailSectionHeader extends StatelessWidget {
  const DesktopRailSectionHeader({
    super.key,
    required this.eyebrow,
    required this.label,
    required this.collapsed,
  });

  final String eyebrow;
  final String label;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
        child: Container(
          height: 1,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Colors.transparent,
                tokens.accent.withValues(alpha: 0.45),
                Colors.transparent,
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 7, 8, 3),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 10,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [tokens.accent, tokens.secondaryAccent],
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            eyebrow,
            style: TextStyle(
              fontSize: 10.8,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.0,
              color: tokens.accent.withValues(alpha: 0.85),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            '· $label',
            style: TextStyle(
              fontSize: 11.4,
              fontWeight: FontWeight.w700,
              color: tokens.secondaryText.withValues(alpha: 0.82),
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面端 2.0 电影级通透主舞台（不对称大屏剧场构图 + 星标置顶 + 横向角色胶片快切带）
class DesktopStudioHeroStage extends StatelessWidget {
  const DesktopStudioHeroStage({
    super.key,
    required this.featured,
    required this.reelCharacters,
    required this.isPinned,
    required this.characterCount,
    required this.pinnedCount,
    required this.ownedBookCount,
    required this.walletBalance,
    required this.preset,
    required this.onResumeChat,
    required this.onTogglePin,
    required this.onSelectReelCharacter,
    required this.onImportCard,
    required this.onOpenThemeStore,
    this.enableBackdropVideo = true,
  });

  final CharacterCardModel featured;
  final List<CharacterCardModel> reelCharacters;
  final bool isPinned;
  final int characterCount;
  final int pinnedCount;
  final int ownedBookCount;
  final double walletBalance;
  final TavernThemePreset preset;
  final VoidCallback onResumeChat;
  final VoidCallback onTogglePin;
  final ValueChanged<CharacterCardModel> onSelectReelCharacter;
  final VoidCallback onImportCard;
  final VoidCallback onOpenThemeStore;
  final bool enableBackdropVideo;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final wideSource = featured.desktopWideBackdropSource ??
        preset.wallpaperAssetFor(isWide: true);
    final wideMeta = featured.desktopWideBackdropSource != null
        ? featured.desktopWideBackdropMeta
        : null;

    final isCompactHero = MediaQuery.sizeOf(context).width < 1180;
    return Container(
      key: const Key('desktop_studio_hero_stage'),
      height: isCompactHero ? 196 : 224,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: tokens.isDark
              ? Colors.white.withValues(alpha: 0.14)
              : featured.accentColor.withValues(alpha: 0.24),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: featured.accentColor.withValues(alpha: 0.14),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: tokens.isDark ? 0.28 : 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 角色 16:9 横版大背景 / 主题 2K 壁纸通透铺满（同源大背景已在播时自动降级为高清封面，避免双解码）
          TavernPortraitImage(
            source: wideSource,
            portraitMeta: wideMeta,
            enableVideo: enableBackdropVideo,
            maxDecodeWidth: 1920,
            alignment: const Alignment(0.15, -0.22),
          ),
          // 2. 电影级非对称暗角渐变（左侧 70% 护字渐变确保高对比度，右侧清晰透出高清立绘与光效）
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: const [0.0, 0.45, 0.72, 1.0],
                colors: [
                  const Color(0xFF0A0D1C).withValues(alpha: 0.94),
                  const Color(0xFF12162B).withValues(alpha: 0.78),
                  featured.accentColor.withValues(alpha: 0.20),
                  const Color(0xFF0A0D1C).withValues(alpha: 0.42),
                ],
              ),
            ),
          ),
          // 3. 顶缘高定双色极光发丝线（静态高质感渲染，零常驻动画重绘开销）
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: DesktopAuroraBorderLine(
              primaryColor: featured.accentColor,
              secondaryColor: tokens.secondaryAccent,
              height: 1.6,
              animate: false,
              opacity: 0.9,
            ),
          ),
          // 4. 左右双区舞台内容
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 16, 18, 14),
            child: LayoutBuilder(
              builder: (ctx, box) {
                final showFilmReel =
                    box.maxWidth >= 680 && reelCharacters.length > 1;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 左侧：主舞台角色剧目信息与主 CTA
                    Expanded(
                      flex: 6,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // 顶部状态与媒介标签组
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      featured.accentColor,
                                      tokens.secondaryAccent,
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Text(
                                  '✦ 剧场聚光主舞台',
                                  style: TextStyle(
                                    fontSize: 11.6,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              if (featured.dynamicBadgeLabel != null) ...[
                                const SizedBox(width: 7),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7.5,
                                    vertical: 2.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color:
                                          Colors.white.withValues(alpha: 0.25),
                                    ),
                                  ),
                                  child: Text(
                                    featured.dynamicBadgeLabel!,
                                    style: const TextStyle(
                                      fontSize: 11.4,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 9),
                              Expanded(
                                child: Text(
                                  '旅伴 $characterCount · 星标 $pinnedCount · 设定集 $ownedBookCount · ¥${walletBalance.toStringAsFixed(2)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.4,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white.withValues(alpha: 0.84),
                                  ),
                                ),
                              ),
                            ],
                          ),

                          // 中部大标题 + 简介
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      '与「${featured.name}」续写今夜的故事',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 21,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                        letterSpacing: 0.25,
                                        shadows: [
                                          Shadow(
                                            blurRadius: 10,
                                            color: Color(0x99000000),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                featured.tagline,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.6,
                                  color: Colors.white.withValues(alpha: 0.84),
                                ),
                              ),
                            ],
                          ),

                          // 底部高定动作条（窄窗自动换行防溢出，任意窗口拉伸零警告）
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: featured.accentColor,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(13),
                                  ),
                                ),
                                onPressed: onResumeChat,
                                icon: const Icon(
                                  Icons.play_arrow_rounded,
                                  size: 18,
                                ),
                                label: const Text(
                                  '推门进入剧场',
                                  style: TextStyle(
                                    fontSize: 13.2,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              _HeroGlassActionBtn(
                                key: Key('desktop_hero_pin_${featured.id}'),
                                icon: isPinned
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                label: isPinned ? '已星标' : '星标置顶',
                                active: isPinned,
                                accentColor: const Color(0xFFFBBF24),
                                onTap: onTogglePin,
                              ),
                              _HeroGlassActionBtn(
                                icon: Icons.file_upload_outlined,
                                label: '导入卡',
                                accentColor: tokens.accent,
                                onTap: onImportCard,
                              ),
                              _HeroGlassActionBtn(
                                icon: Icons.palette_outlined,
                                label: '装扮工坊',
                                accentColor: tokens.secondaryAccent,
                                onTap: onOpenThemeStore,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    // 右侧：角色胶片快切缩略带（悬停/点击实时联动背景）
                    if (showFilmReel) ...[
                      const SizedBox(width: 16),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 264),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              '快速切换聚光角色',
                              style: TextStyle(
                                fontSize: 11.8,
                                fontWeight: FontWeight.w700,
                                color: Colors.white.withValues(alpha: 0.80),
                                letterSpacing: 0.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              height: 76,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                shrinkWrap: true,
                                itemCount: reelCharacters.length.clamp(0, 6),
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 8),
                                itemBuilder: (context, idx) {
                                  final item = reelCharacters[idx];
                                  final selected = item.id == featured.id;
                                  return MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    onEnter: (_) => onSelectReelCharacter(item),
                                    child: GestureDetector(
                                      onTap: () => onSelectReelCharacter(item),
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 180),
                                        width: selected ? 60 : 52,
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border: Border.all(
                                            color: selected
                                                ? item.accentColor
                                                : Colors.white
                                                    .withValues(alpha: 0.28),
                                            width: selected ? 2.0 : 1.0,
                                          ),
                                          boxShadow: selected
                                              ? [
                                                  BoxShadow(
                                                    color: item.accentColor
                                                        .withValues(
                                                            alpha: 0.55),
                                                    blurRadius: 14,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            TavernPortraitImage(
                                              source: item
                                                      .verticalPortraitSource ??
                                                  TavernPortraitImage
                                                      .seraphinaPortrait,
                                              portraitMeta:
                                                  item.verticalPortraitMeta,
                                              enableVideo: false,
                                              maxDecodeWidth: 240,
                                              alignment:
                                                  const Alignment(0, -0.35),
                                              fallbackColors: item.themeColors,
                                            ),
                                            Align(
                                              alignment: Alignment.bottomCenter,
                                              child: Container(
                                                width: double.infinity,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 3,
                                                  vertical: 2,
                                                ),
                                                color: Colors.black
                                                    .withValues(alpha: 0.62),
                                                child: Text(
                                                  item.name,
                                                  maxLines: 1,
                                                  textAlign: TextAlign.center,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontSize: 10.8,
                                                    fontWeight: FontWeight.w700,
                                                    color: Colors.white,
                                                  ),
                                                ),
                                              ),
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
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroGlassActionBtn extends StatefulWidget {
  const _HeroGlassActionBtn({
    super.key,
    required this.icon,
    required this.label,
    required this.accentColor,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final Color accentColor;
  final VoidCallback onTap;
  final bool active;

  @override
  State<_HeroGlassActionBtn> createState() => _HeroGlassActionBtnState();
}

class _HeroGlassActionBtnState extends State<_HeroGlassActionBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active || _hovered;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: active
                ? widget.accentColor.withValues(alpha: 0.24)
                : Colors.white.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active
                  ? widget.accentColor.withValues(alpha: 0.72)
                  : Colors.white.withValues(alpha: 0.22),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 14.5,
                color: widget.active ? widget.accentColor : Colors.white,
              ),
              const SizedBox(width: 5),
              Text(
                widget.label,
                style: const TextStyle(
                  fontSize: 12.6,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面端 2.0 全新重塑的多维标签与筛选控制台：
/// - 第一排：媒介/收藏分段控制岛（全部 / ★ 星标 / ✦ 动态立绘 / 静态）+ 排序胶囊 + 视图密度三段切换 + 档案台显隐开关
/// - 第二排：全新高定琉璃主题标签流（带计数徽章与流光选中描边）
class DesktopStudioFilterConsole extends StatelessWidget {
  const DesktopStudioFilterConsole({
    super.key,
    required this.allTags,
    required this.tagCounts,
    required this.selectedTag,
    required this.onlyPinned,
    required this.pinnedCount,
    required this.dynamicCount,
    required this.totalFilteredCount,
    required this.mediaFilter,
    required this.sortMode,
    required this.viewMode,
    required this.spotlightOpen,
    required this.canShowSpotlight,
    required this.onSelectTag,
    required this.onSelectPinnedOnly,
    required this.onSelectMediaFilter,
    required this.onSelectSortMode,
    required this.onSelectViewMode,
    required this.onToggleSpotlight,
  });

  final List<String> allTags;
  final Map<String, int> tagCounts;
  final String selectedTag;
  final bool onlyPinned;
  final int pinnedCount;
  final int dynamicCount;
  final int totalFilteredCount;
  final DesktopMediaFilter mediaFilter;
  final DesktopHallSortMode sortMode;
  final DesktopHallViewMode viewMode;
  final bool spotlightOpen;
  final bool canShowSpotlight;
  final ValueChanged<String> onSelectTag;
  final ValueChanged<bool> onSelectPinnedOnly;
  final ValueChanged<DesktopMediaFilter> onSelectMediaFilter;
  final ValueChanged<DesktopHallSortMode> onSelectSortMode;
  final ValueChanged<DesktopHallViewMode> onSelectViewMode;
  final VoidCallback onToggleSpotlight;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDark = tokens.isDark;
    final trackColor = isDark
        ? Colors.black.withValues(alpha: 0.24)
        : Color.lerp(tokens.scaffoldBg, tokens.accent, 0.06)!
            .withValues(alpha: 0.68);
    final hairlineColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);

    return RepaintBoundary(
      child: Container(
        key: const Key('desktop_studio_filter_console'),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              tokens.surfaceElevated.withValues(alpha: isDark ? 0.74 : 0.80),
              tokens.surfaceElevated.withValues(alpha: isDark ? 0.66 : 0.72),
            ],
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.09)
                : Colors.white.withValues(alpha: 0.76),
            width: 0.75,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.14 : 0.035),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 上排：左一体化分段胶囊轨道 + 右极简幽灵工具组（降噪去框、主次分明）
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                // 左侧：一体化分段筛选轨道（彻底告别 4 个互相打架的带框药丸）
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: trackColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: hairlineColor, width: 0.65),
                  ),
                  child: Wrap(
                    spacing: 2,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _SegmentPill(
                        key: const Key('desktop_filter_seg_all'),
                        label: '全部',
                        selected: !onlyPinned &&
                            mediaFilter == DesktopMediaFilter.all,
                        tokens: tokens,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelectPinnedOnly(false);
                          onSelectMediaFilter(DesktopMediaFilter.all);
                        },
                      ),
                      _SegmentPill(
                        key: const Key('desktop_filter_seg_pinned'),
                        icon: Icons.star_rounded,
                        label: '星标',
                        count: pinnedCount,
                        selected: onlyPinned,
                        accentOverride: const Color(0xFFF59E0B),
                        tokens: tokens,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelectPinnedOnly(!onlyPinned);
                        },
                      ),
                      _SegmentPill(
                        key: const Key('desktop_filter_seg_dynamic'),
                        icon: Icons.auto_awesome_rounded,
                        label: '动态立绘',
                        count: dynamicCount,
                        selected: !onlyPinned &&
                            mediaFilter == DesktopMediaFilter.dynamicOnly,
                        tokens: tokens,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelectPinnedOnly(false);
                          onSelectMediaFilter(
                            mediaFilter == DesktopMediaFilter.dynamicOnly
                                ? DesktopMediaFilter.all
                                : DesktopMediaFilter.dynamicOnly,
                          );
                        },
                      ),
                      _SegmentPill(
                        key: const Key('desktop_filter_seg_static'),
                        icon: Icons.image_outlined,
                        label: '静态立绘',
                        selected: !onlyPinned &&
                            mediaFilter == DesktopMediaFilter.staticOnly,
                        tokens: tokens,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelectPinnedOnly(false);
                          onSelectMediaFilter(
                            mediaFilter == DesktopMediaFilter.staticOnly
                                ? DesktopMediaFilter.all
                                : DesktopMediaFilter.staticOnly,
                          );
                        },
                      ),
                    ],
                  ),
                ),

                // 右侧：轻量幽灵工具组（一键清筛 + 排序 + 一体化视图切换槽 + 档案开关 + 静谧计数）
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (onlyPinned ||
                        mediaFilter != DesktopMediaFilter.all ||
                        selectedTag != '全部')
                      _MiniToolChip(
                        key: const Key('desktop_clear_filters_btn'),
                        icon: Icons.filter_alt_off_rounded,
                        label: '清除筛选',
                        highlighted: true,
                        tokens: tokens,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelectPinnedOnly(false);
                          onSelectMediaFilter(DesktopMediaFilter.all);
                          onSelectTag('全部');
                        },
                      ),
                    _MiniToolChip(
                      key: const Key('desktop_sort_mode_btn'),
                      icon: Icons.sort_rounded,
                      label: sortMode.label,
                      tokens: tokens,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        final vals = DesktopHallSortMode.values;
                        final next =
                            vals[(vals.indexOf(sortMode) + 1) % vals.length];
                        onSelectSortMode(next);
                      },
                    ),
                    if (canShowSpotlight)
                      _MiniToolChip(
                        key: const Key('desktop_toggle_spotlight_btn'),
                        icon: spotlightOpen
                            ? Icons.view_sidebar_rounded
                            : Icons.view_sidebar_outlined,
                        label: spotlightOpen ? '收起档案' : '展开档案',
                        highlighted: spotlightOpen,
                        tokens: tokens,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onToggleSpotlight();
                        },
                      ),
                    // 极淡竖向分隔丝
                    Container(
                      width: 1,
                      height: 14,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      color: hairlineColor,
                    ),
                    // 与左侧呼应的一体化视图密度微槽道
                    Container(
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        color: trackColor,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: hairlineColor, width: 0.65),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ViewModeBtn(
                            key: const Key('desktop_view_mode_cinema'),
                            tooltip: '剧场宽幅模式',
                            icon: Icons.view_carousel_rounded,
                            selected: viewMode == DesktopHallViewMode.cinema,
                            tokens: tokens,
                            onTap: () =>
                                onSelectViewMode(DesktopHallViewMode.cinema),
                          ),
                          _ViewModeBtn(
                            key: const Key('desktop_view_mode_poster'),
                            tooltip: '精装海报墙',
                            icon: Icons.grid_view_rounded,
                            selected: viewMode == DesktopHallViewMode.poster,
                            tokens: tokens,
                            onTap: () =>
                                onSelectViewMode(DesktopHallViewMode.poster),
                          ),
                          _ViewModeBtn(
                            key: const Key('desktop_view_mode_compact'),
                            tooltip: '紧凑高密度陈列',
                            icon: Icons.apps_rounded,
                            selected: viewMode == DesktopHallViewMode.compact,
                            tokens: tokens,
                            onTap: () =>
                                onSelectViewMode(DesktopHallViewMode.compact),
                          ),
                        ],
                      ),
                    ),
                    // 静谧轻量总数角标（去粉底大胶囊，回归克制阅读节奏）
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: tokens.accent.withValues(alpha: 0.72),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '$totalFilteredCount 位旅伴',
                            style: TextStyle(
                              fontSize: 12.4,
                              fontWeight: FontWeight.w500,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),

            // 下排：极淡渐隐呼吸分割丝 + 杂志风轻琉璃主题标签带
            if (allTags.length > 1) ...[
              Container(
                height: 0.7,
                margin: const EdgeInsets.symmetric(vertical: 8.5),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      hairlineColor,
                      hairlineColor,
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.08, 0.92, 1.0],
                  ),
                ),
              ),
              SizedBox(
                height: 27,
                child: Row(
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.local_offer_outlined,
                          size: 12.5,
                          color: tokens.secondaryText.withValues(alpha: 0.72),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '标签',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: tokens.secondaryText.withValues(alpha: 0.82),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        itemCount: allTags.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (context, index) {
                          final tag = allTags[index];
                          final selected = tag == selectedTag;
                          final count = tagCounts[tag];
                          return _StudioTagChip(
                            label: tag,
                            count: count,
                            selected: selected,
                            tokens: tokens,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              onSelectTag(tag);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SegmentPill extends StatefulWidget {
  const _SegmentPill({
    super.key,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
    this.icon,
    this.count,
    this.accentOverride,
  });

  final String label;
  final bool selected;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;
  final IconData? icon;
  final int? count;
  final Color? accentOverride;

  @override
  State<_SegmentPill> createState() => _SegmentPillState();
}

class _SegmentPillState extends State<_SegmentPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final accent = widget.accentOverride ?? t.accent;
    final active = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 10.5, vertical: 5),
          decoration: BoxDecoration(
            gradient: active
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      accent.withValues(alpha: 0.92),
                      Color.lerp(accent, t.secondaryAccent, 0.28)!
                          .withValues(alpha: 0.90),
                    ],
                  )
                : null,
            color: active
                ? null
                : (_hovered
                    ? (t.isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.white.withValues(alpha: 0.72))
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: accent.withValues(alpha: 0.24),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(
                  widget.icon,
                  size: 13,
                  color: active
                      ? Colors.white
                      : (_hovered
                          ? accent
                          : accent.withValues(alpha: 0.80)),
                ),
                const SizedBox(width: 4.5),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 12.6,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  letterSpacing: 0.12,
                  color: active
                      ? Colors.white
                      : (_hovered ? t.primaryText : t.primaryText.withValues(alpha: 0.86)),
                ),
              ),
              if (widget.count != null) ...[
                const SizedBox(width: 4),
                Text(
                  '${widget.count}',
                  style: TextStyle(
                    fontSize: 12.0,
                    fontWeight: FontWeight.w600,
                    color: active
                        ? Colors.white.withValues(alpha: 0.88)
                        : t.secondaryText.withValues(alpha: 0.84),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StudioTagChip extends StatefulWidget {
  const _StudioTagChip({
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
    this.count,
  });

  final String label;
  final bool selected;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;
  final int? count;

  @override
  State<_StudioTagChip> createState() => _StudioTagChipState();
}

class _StudioTagChipState extends State<_StudioTagChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final active = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 9.5, vertical: 3.5),
          decoration: BoxDecoration(
            color: active
                ? t.accent.withValues(alpha: t.isDark ? 0.22 : 0.12)
                : (_hovered
                    ? (t.isDark
                        ? Colors.white.withValues(alpha: 0.10)
                        : Colors.white.withValues(alpha: 0.82))
                    : (t.isDark
                        ? Colors.white.withValues(alpha: 0.045)
                        : Colors.white.withValues(alpha: 0.48))),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active
                  ? t.accent.withValues(alpha: 0.42)
                  : (_hovered
                      ? t.accent.withValues(alpha: 0.24)
                      : Colors.transparent),
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.label == '全部' ? '全部标签' : '# ${widget.label}',
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  letterSpacing: 0.1,
                  color: active
                      ? t.accent
                      : (_hovered ? t.primaryText : t.primaryText.withValues(alpha: 0.84)),
                ),
              ),
              if (widget.count != null) ...[
                const SizedBox(width: 4.5),
                Text(
                  '${widget.count}',
                  style: TextStyle(
                    fontSize: 11.8,
                    fontWeight: FontWeight.w500,
                    color: active
                        ? t.accent.withValues(alpha: 0.80)
                        : t.secondaryText.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniToolChip extends StatefulWidget {
  const _MiniToolChip({
    super.key,
    required this.icon,
    required this.label,
    required this.tokens,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  State<_MiniToolChip> createState() => _MiniToolChipState();
}

class _MiniToolChipState extends State<_MiniToolChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final active = widget.highlighted;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5.5),
          decoration: BoxDecoration(
            color: _hovered
                ? (t.isDark
                    ? Colors.white.withValues(alpha: 0.10)
                    : Colors.white.withValues(alpha: 0.78))
                : (active
                    ? t.accent.withValues(alpha: t.isDark ? 0.14 : 0.08)
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: _hovered
                  ? t.accent.withValues(alpha: 0.25)
                  : Colors.transparent,
              width: 0.7,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 13.5,
                color: active || _hovered
                    ? t.accent
                    : t.secondaryText.withValues(alpha: 0.90),
              ),
              const SizedBox(width: 4.5),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 12.4,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  letterSpacing: 0.1,
                  color: active || _hovered
                      ? t.primaryText
                      : t.primaryText.withValues(alpha: 0.86),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ViewModeBtn extends StatelessWidget {
  const _ViewModeBtn({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final bool selected;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = tokens.isDark;
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 26,
            height: 24,
            decoration: BoxDecoration(
              color: selected
                  ? (isDark
                      ? tokens.accent.withValues(alpha: 0.28)
                      : Colors.white.withValues(alpha: 0.95))
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.22 : 0.08,
                        ),
                        blurRadius: 5,
                        offset: const Offset(0, 1.5),
                      ),
                    ]
                  : null,
            ),
            alignment: Alignment.center,
            child: Icon(
              icon,
              size: 14,
              color: selected
                  ? tokens.accent
                  : tokens.secondaryText.withValues(alpha: 0.85),
            ),
          ),
        ),
      ),
    );
  }
}
