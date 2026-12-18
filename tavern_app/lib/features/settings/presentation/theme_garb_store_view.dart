import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/platform/desktop_window_helper.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/domain/portrait_media.dart';
import 'custom_background_sheet.dart';

/// B站个性装扮风：全方位二次元主题装扮屋
/// 每套主题同步特化：1080P 高清全屏壁纸、8 系电影级动态特效、2.5D 微呼吸、头像挂件、编号铭牌与全局气泡配色
class ThemeGarbStoreView extends ConsumerStatefulWidget {
  const ThemeGarbStoreView({super.key});

  @override
  ConsumerState<ThemeGarbStoreView> createState() => _ThemeGarbStoreViewState();
}

class _ThemeGarbStoreViewState extends ConsumerState<ThemeGarbStoreView> {
  String? _manualCategory; // 用户手动切换的分类覆盖；null 表示自动跟随账号性别隔开展示

  void _equipPreset(TavernThemePreset preset) {
    HapticFeedback.selectionClick();
    final notifier = ref.read(uiPreferencesProvider.notifier);
    final previousPreset = ref.read(uiPreferencesProvider).preset;
    notifier.setPreset(preset);
    final messenger = ScaffoldMessenger.of(context);
    final accent = tokensForPreset(preset).accent;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 3500),
        content: Row(
          children: [
            Expanded(
              child: Text('已换上「${preset.fullTitle}」(${preset.serialCode})'),
            ),
            if (previousPreset != preset) ...[
              const SizedBox(width: 8),
              TextButton(
                key: const Key('dressup_snackbar_undo_btn'),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  notifier.setPreset(previousPreset);
                  messenger.hideCurrentSnackBar();
                },
                child: const Text(
                  '撤销',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _performanceHintForPreset(TavernThemePreset preset) {
    final hasFx = preset.ambientEffect != ThemeAmbientEffectType.none;
    final src = preset.wallpaperAssetFor(isWide: true);
    final isDynamicWall = PortraitMediaTypeExt.inferFromUrl(src).isDynamic;
    if (isDynamicWall && hasFx) return '动态壁纸 + 粒子特效（移动端自动省电降档）';
    if (isDynamicWall) return '动态循环壁纸';
    if (hasFx) return '高清壁纸 + 氛围粒子';
    return '纯色极简低耗';
  }

  /// 点击装扮头图：呼出全屏沉浸试穿预览弹窗（实时预览 1080P 壁纸、8 系特效、微呼吸与聊天气泡）
  void _showThemeImmersivePreview(
    TavernThemePreset preset, {
    required String? userAvatar,
    required String userNickname,
  }) {
    final previewTokens = tokensForPreset(preset);
    final prefs = ref.read(uiPreferencesProvider);
    final isEquipped = prefs.preset == preset;

    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭主题预览',
      barrierColor: Colors.black.withOpacityCompat(0.76),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (dialogCtx, _, __) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 680),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  decoration: BoxDecoration(
                    color: previewTokens.scaffoldBg,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: previewTokens.accent.withOpacityCompat(0.62),
                      width: 1.4,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: previewTokens.accent.withOpacityCompat(0.28),
                        blurRadius: 34,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 1. 1080P 高清壁纸 / 双端动态 MP4 预览 + 2.5D 微呼吸
                      if (previewTokens.hasHomeHeroBanner)
                        Builder(
                          builder: (ctx) {
                            final widePreview = MediaQuery.sizeOf(ctx).width >= 820;
                            final previewSource =
                                preset.wallpaperAssetFor(isWide: widePreview);
                            final allowPreviewVideo = isSafeForInlineWebVideo(
                              ctx,
                              isPrimaryStage: true,
                            );
                            final previewType =
                                PortraitMediaTypeExt.inferFromUrl(previewSource);
                            final actuallyDynamic =
                                previewType == PortraitMediaType.animatedImage ||
                                    (previewType.isDynamic && allowPreviewVideo);
                            return LivingPortraitMotion(
                              enabled: prefs.portraitBreathing && !actuallyDynamic,
                              maxScale: 1.036,
                              maxOffsetY: 3.5,
                              child: TavernPortraitImage(
                                source: previewSource,
                                enableVideo: allowPreviewVideo,
                                maxDecodeWidth:
                                    recommendedBackdropDecodeWidth(ctx),
                                alignment: preset.wallpaperAlignment,
                                fit: BoxFit.cover,
                              ),
                            );
                          },
                        )
                      else
                        ColoredBox(color: previewTokens.scaffoldBg),

                      // 2. 通透柔雾可读性渐隐遮罩
                      IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0.0, 0.42, 0.78, 1.0],
                              colors: [
                                Colors.black.withOpacityCompat(0.26),
                                previewTokens.scaffoldBg.withOpacityCompat(
                                  previewTokens.isDark ? 0.34 : 0.42,
                                ),
                                previewTokens.scaffoldBg.withOpacityCompat(
                                  previewTokens.isDark ? 0.84 : 0.88,
                                ),
                                previewTokens.scaffoldBg,
                              ],
                            ),
                          ),
                        ),
                      ),

                      // 3. 主题专属 8 系电影级动态氛围特效预览
                      if (preset.ambientEffect != ThemeAmbientEffectType.none)
                        ThemeAmbientOverlay(
                          effectType: preset.ambientEffect,
                          primaryColor: previewTokens.accent,
                          secondaryColor: previewTokens.secondaryAccent,
                          particleCount: 22,
                          isDark: previewTokens.isDark,
                          level: prefs.effectLevel == AmbientEffectLevel.minimal
                              ? AmbientEffectLevel.standard
                              : prefs.effectLevel,
                        ),

                      // 4. 顶部控制栏与底部沉浸试穿信息
                      SafeArea(
                        top: false,
                        bottom: false,
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 14, 10, 0),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        GarbSerialBadge(
                                          preset: preset,
                                          mini: true,
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: previewTokens.accent
                                                .withOpacityCompat(0.82),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            isEquipped ? '当前已装备' : '试穿预览中',
                                            style: const TextStyle(
                                              fontSize: 11.2,
                                              fontWeight: FontWeight.w700,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withOpacityCompat(0.48),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(
                                              color: Colors.white
                                                  .withOpacityCompat(0.26),
                                            ),
                                          ),
                                          child: Text(
                                            preset.effectBadgeLabel,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11.4,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    style: IconButton.styleFrom(
                                      backgroundColor:
                                          Colors.black.withOpacityCompat(0.45),
                                    ),
                                    onPressed: () => Navigator.pop(dialogCtx),
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            // 模拟实景气泡配色预览
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Container(
                                      constraints:
                                          const BoxConstraints(maxWidth: 270),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 13,
                                        vertical: 9,
                                      ),
                                      decoration: BoxDecoration(
                                        color: previewTokens.aiBubbleBg,
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(
                                          color: previewTokens.glassBorder,
                                        ),
                                      ),
                                      child: RichText(
                                        text: TextSpan(
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            height: 1.45,
                                            color: previewTokens.narrationText,
                                          ),
                                          children: [
                                            const TextSpan(text: '星光落进檐角，她抬眸浅笑：'),
                                            TextSpan(
                                              text: '「今晚的氛围真温柔呢。」',
                                              style: TextStyle(
                                                color: previewTokens.dialogueAccent,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 13,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: previewTokens.userBubbleBg,
                                        borderRadius: BorderRadius.circular(16),
                                      ),
                                      child: const Text(
                                        '这套主题的特效与壁纸好细腻！',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            // 底部信息与一键换装
                            Container(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                              decoration: BoxDecoration(
                                color: previewTokens.surfaceElevated
                                    .withOpacityCompat(0.92),
                                border: Border(
                                  top: BorderSide(color: previewTokens.glassBorder),
                                ),
                              ),
                              child: Row(
                                children: [
                                  TavernUserAvatar(
                                    source: userAvatar,
                                    fallbackText: userNickname,
                                    accentColor: previewTokens.accent,
                                    radius: 21,
                                    frameStyle: preset.frameStyle,
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          preset.fullTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w800,
                                            color: previewTokens.primaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          preset.subtitle,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.6,
                                            color: previewTokens.secondaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          _performanceHintForPreset(preset),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.4,
                                            fontWeight: FontWeight.w600,
                                            color: previewTokens.accent,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: previewTokens.accent,
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                    ),
                                    onPressed: isEquipped
                                        ? null
                                        : () {
                                            Navigator.pop(dialogCtx);
                                            _equipPreset(preset);
                                          },
                                    child: Text(
                                      isEquipped ? '使用中' : '立即换装',
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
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
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeTokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final user = ref.watch(authControllerProvider).user;
    final gender = user?.gender ?? '';

    // 按账号性别自动隔离默认展示：女生默认只看心动男神，男生默认只看二次元少女/经典
    final defaultCategory = gender == 'female'
        ? 'husband'
        : (gender == 'male' ? 'girl' : 'all');
    final activeCategory = _manualCategory ?? defaultCategory;

    final filteredPresets = TavernThemePreset.values.where((preset) {
      if (activeCategory == 'scenic') return preset.isScenicWallpaperTheme;
      if (activeCategory == 'husband') return preset.isHusbandTheme;
      if (activeCategory == 'girl') return !preset.isHusbandTheme;
      return true;
    }).toList();

    final husbandCount =
        TavernThemePreset.values.where((p) => p.isHusbandTheme).length;
    final scenicCount =
        TavernThemePreset.values.where((p) => p.isScenicWallpaperTheme).length;
    final girlCount = TavernThemePreset.values.length - husbandCount;
    final totalCount = TavernThemePreset.values.length;
    final categoryItems = gender == 'female'
        ? [
            (key: 'husband', label: '心动男神 ($husbandCount)'),
            (key: 'scenic', label: '1080P 场景 ($scenicCount)'),
            (key: 'all', label: '全部装扮 ($totalCount)'),
          ]
        : gender == 'male'
            ? [
                (key: 'girl', label: '少女/经典 ($girlCount)'),
                (key: 'scenic', label: '1080P 场景 ($scenicCount)'),
                (key: 'all', label: '全部装扮 ($totalCount)'),
              ]
            : [
                (key: 'all', label: '全部 ($totalCount)'),
                (key: 'scenic', label: '1080P 场景 ($scenicCount)'),
                (key: 'husband', label: '心动男神 ($husbandCount)'),
                (key: 'girl', label: '少女/经典 ($girlCount)'),
              ];

    final isDesktop = isDesktopTavernLayout(context);
    final isTablet = isTabletTavernLayout(context);

    if (isDesktop || isTablet) {
      final hPad = isTablet ? 20.0 : 0.0;
      return CustomScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, isTablet ? 4 : 0, hPad, 12),
              child: _CustomBackgroundBannerCard(
                prefs: prefs,
                onTapHome: () => showCustomBackgroundSheet(
                  context,
                  initialScope: CustomBackgroundScope.home,
                ),
                onTapDrawer: () => showCustomBackgroundSheet(
                  context,
                  initialScope: CustomBackgroundScope.drawerBanner,
                ),
                onTapChat: () => showCustomBackgroundSheet(
                  context,
                  initialScope: CustomBackgroundScope.globalChat,
                ),
                onSelectEffectLevel: (lv) {
                  HapticFeedback.selectionClick();
                  prefsNotifier.setEffectLevel(lv);
                },
                onToggleBreathing: () {
                  HapticFeedback.selectionClick();
                  prefsNotifier.setPortraitBreathing(!prefs.portraitBreathing);
                },
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
              child: SingleChildScrollView(
                key: const Key('theme_category_filter_bar'),
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                child: Row(
                  children: [
                    for (var i = 0; i < categoryItems.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      TavernFilterPill(
                        label: categoryItems[i].label,
                        selected: activeCategory == categoryItems[i].key,
                        accent: activeTokens.accent,
                        onTap: () => setState(
                          () => _manualCategory = categoryItems[i].key,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          SliverLayoutBuilder(
            builder: (ctx, sliverConstraints) {
              final w = sliverConstraints.crossAxisExtent - hPad * 2;
              // 桌面宽屏放开装扮画廊视野：1360px+ 展示 4 列、880px+ 展示 3 列（不再把 1280px 窗口挤成 2 张超宽卡片）
              final cols = w >= 1360 ? 4 : (w >= 880 ? 3 : 2);
              return SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                sliver: SliverGrid(
                  key: const Key('garb_multi_grid'),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    mainAxisExtent: isDesktop ? 250 : 254,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final preset = filteredPresets[index];
                      final isEquipped = prefs.preset == preset;
                      final previewTokens = tokensForPreset(preset);
                      final card = _GarbSkinCard(
                        preset: preset,
                        previewTokens: previewTokens,
                        userAvatar: user?.avatarUrl,
                        userNickname: user?.nickname ?? '旅人',
                        isEquipped: isEquipped,
                        effectLevel: prefs.effectLevel,
                        blur: prefs.glassBlur,
                        onPreview: () => _showThemeImmersivePreview(
                          preset,
                          userAvatar: user?.avatarUrl,
                          userNickname: user?.nickname ?? '旅人',
                        ),
                        onEquip: () => _equipPreset(preset),
                      );
                      if (!isDesktop) return card;
                      return DesktopHoloTiltCard(
                        accentColor: previewTokens.accent,
                        secondaryColor: previewTokens.secondaryAccent,
                        borderRadius: BorderRadius.circular(16),
                        maxTiltDeg: 3.2,
                        hoverElevationY: -3.5,
                        child: card,
                      );
                    },
                    childCount: filteredPresets.length,
                    addAutomaticKeepAlives: false,
                  ),
                ),
              );
            },
          ),
        ],
      );
    }

    final isMobileWeb = isMobileWebViewport(context);
    // 移动端改为真正按需懒加载的 ListView.builder，避免一次性实例化全部 22 套主题卡片导致手机网页内存暴涨
    return ListView.builder(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      cacheExtent: isMobileWeb ? 180 : 520,
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 28),
      itemCount: 3 + filteredPresets.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 16,
                  color: activeTokens.accent,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    gender == 'female'
                        ? '已为你甄选「心动男神」· 点封面可沉浸试穿 2K 实景'
                        : gender == 'male'
                            ? '已为你甄选「少女 / 经典」· 点封面可沉浸试穿 2K 实景'
                            : '二次元高定装扮 · 8 系特效 + 2K 壁纸 · 点封面全屏试穿',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: activeTokens.secondaryText,
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        if (index == 1) {
          // 自定义背景 + 特效画质精调一体化卡片
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _CustomBackgroundBannerCard(
              prefs: prefs,
              onTapHome: () => showCustomBackgroundSheet(
                context,
                initialScope: CustomBackgroundScope.home,
              ),
              onTapDrawer: () => showCustomBackgroundSheet(
                context,
                initialScope: CustomBackgroundScope.drawerBanner,
              ),
              onTapChat: () => showCustomBackgroundSheet(
                context,
                initialScope: CustomBackgroundScope.globalChat,
              ),
              onSelectEffectLevel: (lv) {
                HapticFeedback.selectionClick();
                prefsNotifier.setEffectLevel(lv);
              },
              onToggleBreathing: () {
                HapticFeedback.selectionClick();
                prefsNotifier.setPortraitBreathing(!prefs.portraitBreathing);
              },
            ),
          );
        }
        if (index == 2) {
          // 单行紧凑分类筛选胶囊（与酒馆书架筛选栏风格统一，避免换行占用过多纵向空间）
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SingleChildScrollView(
              key: const Key('theme_category_filter_bar'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  for (var i = 0; i < categoryItems.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    TavernFilterPill(
                      label: categoryItems[i].label,
                      selected: activeCategory == categoryItems[i].key,
                      accent: activeTokens.accent,
                      onTap: () => setState(
                        () => _manualCategory = categoryItems[i].key,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        final preset = filteredPresets[index - 3];
        final isEquipped = prefs.preset == preset;
        final previewTokens = tokensForPreset(preset);
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _GarbSkinCard(
            preset: preset,
            previewTokens: previewTokens,
            userAvatar: user?.avatarUrl,
            userNickname: user?.nickname ?? '旅人',
            isEquipped: isEquipped,
            effectLevel: prefs.effectLevel,
            blur: prefs.glassBlur,
            onPreview: () => _showThemeImmersivePreview(
              preset,
              userAvatar: user?.avatarUrl,
              userNickname: user?.nickname ?? '旅人',
            ),
            onEquip: () => _equipPreset(preset),
          ),
        );
      },
    );
  }
}

class _GarbSkinCard extends StatefulWidget {
  const _GarbSkinCard({
    required this.preset,
    required this.previewTokens,
    required this.userAvatar,
    required this.userNickname,
    required this.isEquipped,
    required this.effectLevel,
    required this.blur,
    required this.onPreview,
    required this.onEquip,
  });

  final TavernThemePreset preset;
  final TavernThemeTokens previewTokens;
  final String? userAvatar;
  final String userNickname;
  final bool isEquipped;
  final AmbientEffectLevel effectLevel;
  final double blur;
  final VoidCallback onPreview;
  final VoidCallback onEquip;

  @override
  State<_GarbSkinCard> createState() => _GarbSkinCardState();
}

class _GarbSkinCardState extends State<_GarbSkinCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final previewTokens = widget.previewTokens;
    final isEquipped = widget.isEquipped;
    final effectLevel = widget.effectLevel;
    final currentTokens = context.tavernTokens;
    final bannerMediaType = PortraitMediaTypeExt.inferFromUrl(preset.bannerAsset);
    final wallMediaType =
        PortraitMediaTypeExt.inferFromUrl(preset.wallpaperAsset);
    final isDynamicBanner = bannerMediaType.isDynamic || wallMediaType.isDynamic;
    final dynamicBannerLabel =
        (bannerMediaType == PortraitMediaType.video ||
                wallMediaType == PortraitMediaType.video)
            ? (preset.bannerAsset.contains('_2k') ? '动态 MP4 · 2K' : '动态 MP4')
            : '动态 WebP';
    final has1080pWall = preset.wallpaperAsset.startsWith('assets/wallpapers/') ||
        preset.bannerAsset.startsWith('assets/wallpapers/');
    // Windows 桌面端列表卡片默认使用高清封面，悬停单卡时实时激活该卡的动态 MP4 与专属粒子预览，
    // 避免同时并发解码多路 2K 视频 + 多套粒子控制器拖慢帧率与内存。
    final allowCardVideo = isWindowsDesktopApp
        ? _hovered
        : isSafeForInlineWebVideo(context, isPrimaryStage: false);
    final showCardAmbientFx = preset.ambientEffect != ThemeAmbientEffectType.none &&
        effectLevel != AmbientEffectLevel.minimal &&
        (!isWindowsDesktopApp || _hovered || isEquipped);

    return RepaintBoundary(
      child: MouseRegion(
        onEnter: isWindowsDesktopApp ? (_) => setState(() => _hovered = true) : null,
        onExit: isWindowsDesktopApp ? (_) => setState(() => _hovered = false) : null,
        child: TavernPressScale(
        pressedScale: 0.985,
        child: Container(
          decoration: BoxDecoration(
            color: currentTokens.surfaceElevated
                .withOpacityCompat(isWindowsDesktopApp ? 0.90 : 1.0),
            borderRadius: BorderRadius.circular(isWindowsDesktopApp ? 16 : 22),
            border: Border.all(
              color: isEquipped
                  ? previewTokens.accent.withOpacityCompat(0.75)
                  : (_hovered
                      ? previewTokens.accent.withOpacityCompat(0.42)
                      : (currentTokens.isDark
                          ? Colors.white.withOpacityCompat(0.09)
                          : Colors.white.withOpacityCompat(0.72))),
              width: isEquipped ? 1.25 : 0.75,
            ),
            boxShadow: [
              BoxShadow(
                color: (isEquipped || _hovered ? previewTokens.accent : Colors.black)
                    .withOpacityCompat(isEquipped ? 0.16 : (_hovered ? 0.12 : 0.055)),
                blurRadius: 16,
                spreadRadius: -2,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. 顶部装扮高清头图预览（点击可呼出全屏沉浸试穿弹窗）
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: widget.onPreview,
                  child: SizedBox(
                  height: isDesktopTavernLayout(context) ? 172 : 170,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (previewTokens.hasHomeHeroBanner)
                        TavernPortraitImage(
                          source: preset.bannerAsset,
                          enableVideo: allowCardVideo,
                          maxDecodeWidth: recommendedCardDecodeWidth(
                            context,
                            desktopWidth: 1080,
                          ),
                          alignment: preset.isScenicWallpaperTheme ||
                                  preset.bannerAsset
                                      .startsWith('assets/wallpapers/') ||
                                  bannerMediaType == PortraitMediaType.video
                              ? const Alignment(0, -0.22)
                              : (isDynamicBanner
                                  ? const Alignment(0, -0.44)
                                  : const Alignment(0, -0.52)),
                        )
                      else
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                previewTokens.scaffoldBg,
                                previewTokens.surfaceElevated,
                              ],
                            ),
                          ),
                        ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.46, 0.78, 1.0],
                            colors: [
                              Colors.black.withOpacityCompat(0.10),
                              Colors.transparent,
                              Colors.black.withOpacityCompat(0.52),
                              Colors.black.withOpacityCompat(0.84),
                            ],
                          ),
                        ),
                      ),
                      // 皮肤专属 8 系电影级动态粒子氛围特效预览
                      if (showCardAmbientFx)
                        ThemeAmbientOverlay(
                          effectType: preset.ambientEffect,
                          primaryColor: previewTokens.accent,
                          secondaryColor: previewTokens.secondaryAccent,
                          particleCount: 11,
                          isDark: true,
                          level: effectLevel,
                          enableAtmosphericGlow: false,
                        ),
                      // 左上角全屏预览轻提示徽章
                      Positioned(
                        top: 10,
                        left: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7.5,
                            vertical: 3.2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacityCompat(0.42),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: Colors.white.withOpacityCompat(0.22),
                              width: 0.7,
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.fullscreen_rounded,
                                size: 11.5,
                                color: Colors.white,
                              ),
                              SizedBox(width: 2.5),
                              Text(
                                '试穿',
                                style: TextStyle(
                                  fontSize: 11.4,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // 右上角画质标记（动态 WebP / 1080P 高清）+ 专属特效徽标胶囊
                      Positioned(
                        top: 10,
                        right: 10,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isDynamicBanner) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7.5,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      previewTokens.accent,
                                      previewTokens.secondaryAccent,
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  dynamicBannerLabel,
                                  style: const TextStyle(
                                    fontSize: 11.4,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                            ] else if (has1080pWall) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: previewTokens.accent.withOpacityCompat(0.88),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Text(
                                  '1080P',
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                            ],
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacityCompat(0.46),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: Colors.white.withOpacityCompat(0.24),
                                  width: 0.7,
                                ),
                              ),
                              child: Text(
                                preset.effectBadgeLabel,
                                style: const TextStyle(
                                  fontSize: 11.4,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      // 底部区域：左侧头像挂件 + 右侧「标题 / 色板圆点与编号胶囊」
                      Positioned(
                        left: 14,
                        right: 12,
                        bottom: 9,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            TavernUserAvatar(
                              source: widget.userAvatar,
                              fallbackText: widget.userNickname,
                              accentColor: previewTokens.accent,
                              radius: 20,
                              frameStyle: preset.frameStyle,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    preset.fullTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                      shadows: [
                                        Shadow(
                                          blurRadius: 6,
                                          color: Color(0xCC000000),
                                          offset: Offset(0, 1),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    children: [
                                      _ColorDot(color: previewTokens.scaffoldBg),
                                      const SizedBox(width: 5),
                                      _ColorDot(color: previewTokens.accent),
                                      const SizedBox(width: 5),
                                      _ColorDot(color: previewTokens.secondaryAccent),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Align(
                                          alignment: Alignment.centerRight,
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment: Alignment.centerRight,
                                            child: GarbSerialBadge(
                                              preset: preset,
                                              mini: true,
                                            ),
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
                    ],
                  ),
                ),
                ),
              ),

              // 2. 底部介绍与立即换装按钮
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        preset.subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: currentTokens.secondaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      height: 34,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: previewTokens.accent,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              previewTokens.accent.withOpacityCompat(0.18),
                          disabledForegroundColor: previewTokens.accent,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        onPressed: isEquipped ? null : widget.onEquip,
                        child: Text(
                          isEquipped ? '装扮中 ✓' : '立即换装',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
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
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 11,
      height: 11,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Colors.white70, width: 1),
      ),
    );
  }
}

class _CustomBackgroundBannerCard extends StatelessWidget {
  const _CustomBackgroundBannerCard({
    required this.prefs,
    required this.onTapHome,
    required this.onTapDrawer,
    required this.onTapChat,
    required this.onSelectEffectLevel,
    required this.onToggleBreathing,
  });

  final UiPreferences prefs;
  final VoidCallback onTapHome;
  final VoidCallback onTapDrawer;
  final VoidCallback onTapChat;
  final ValueChanged<AmbientEffectLevel> onSelectEffectLevel;
  final VoidCallback onToggleBreathing;

  static String _describeUrl(String? rawUrl, String emptyFallback) {
    final clean = rawUrl?.trim() ?? '';
    if (clean.isEmpty) return emptyFallback;
    final type = PortraitMediaTypeExt.inferFromUrl(clean);
    if (!type.isDynamic) return '已自定义';
    final fmt = PortraitMediaTypeExt.inferFormatFromUrl(clean);
    return type.labelFor(format: fmt);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDesktop = isDesktopTavernLayout(context);

    // 桌面宽屏采用轻盈单行琉璃控制条，彻底告别原本 180px 臃肿大白框，把屏幕主视野留给二次元装扮画廊
    if (isDesktop) {
      return Container(
        key: const Key('desktop_garb_compact_toolbar'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: tokens.surfaceElevated.withOpacityCompat(
            tokens.isDark ? 0.74 : 0.80,
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: prefs.hasAnyCustomBackground
                ? tokens.accent.withOpacityCompat(0.32)
                : (tokens.isDark
                    ? Colors.white.withOpacityCompat(0.09)
                    : Colors.white.withOpacityCompat(0.74)),
            width: 0.75,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacityCompat(
                tokens.isDark ? 0.14 : 0.035,
              ),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            // 左侧：自定义背景三入口紧凑琉璃胶囊
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.wallpaper_rounded,
                      size: 14.5,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '自定义背景与光影特效',
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.15,
                        color: tokens.primaryText,
                      ),
                    ),
                  ],
                ),
                _DesktopBgCompactPill(
                  label: '首页背景',
                  subtitle: _describeUrl(prefs.customHomeBackgroundUrl, '跟随主题'),
                  imageUrl: prefs.customHomeBackgroundUrl,
                  metaMap: prefs.backgroundMetaByKey['home'],
                  accent: tokens.accent,
                  onTap: onTapHome,
                ),
                _DesktopBgCompactPill(
                  label: '侧边头图',
                  subtitle: _describeUrl(prefs.customDrawerBannerUrl, '跟随主题'),
                  imageUrl: prefs.customDrawerBannerUrl,
                  metaMap: prefs.backgroundMetaByKey['drawer'],
                  accent: tokens.accent,
                  onTap: onTapDrawer,
                ),
                _DesktopBgCompactPill(
                  label: '聊天背景',
                  subtitle: _describeUrl(prefs.customChatBackgroundUrl, '跟随立绘'),
                  imageUrl: prefs.customChatBackgroundUrl,
                  metaMap: prefs.backgroundMetaByKey['chat'],
                  accent: tokens.accent,
                  onTap: onTapChat,
                ),
              ],
            ),
            // 右侧：粒子特效档位与 2.5D 微呼吸精调
            SingleChildScrollView(
              key: const Key('theme_effect_quick_bar'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '特效：',
                    style: TextStyle(
                      fontSize: 12.4,
                      fontWeight: FontWeight.w500,
                      color: tokens.secondaryText,
                    ),
                  ),
                  for (final lv in AmbientEffectLevel.values) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: _MiniControlChip(
                        label: lv.label,
                        selected: prefs.effectLevel == lv,
                        accent: tokens.accent,
                        onTap: () => onSelectEffectLevel(lv),
                      ),
                    ),
                  ],
                  const SizedBox(width: 3),
                  _MiniControlChip(
                    label: prefs.portraitBreathing ? '✨ 微呼吸开' : '微呼吸关',
                    selected: prefs.portraitBreathing,
                    accent: tokens.accent,
                    onTap: onToggleBreathing,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 9),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: prefs.hasAnyCustomBackground
              ? tokens.accent.withOpacityCompat(0.5)
              : tokens.glassBorder,
          width: prefs.hasAnyCustomBackground ? 1.2 : 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.05),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.wallpaper_rounded,
                  size: 16,
                  color: tokens.accent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自定义背景与光影特效',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '支持 1080P 壁纸、WebP / GIF / MP4 / Live2D 与实时粒子档位',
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
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _BgEntryTile(
                  label: '首页背景',
                  subtitle: _describeUrl(prefs.customHomeBackgroundUrl, '跟随主题'),
                  imageUrl: prefs.customHomeBackgroundUrl,
                  metaMap: prefs.backgroundMetaByKey['home'],
                  accent: tokens.accent,
                  onTap: onTapHome,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _BgEntryTile(
                  label: '侧边头图',
                  subtitle: _describeUrl(prefs.customDrawerBannerUrl, '跟随主题'),
                  imageUrl: prefs.customDrawerBannerUrl,
                  metaMap: prefs.backgroundMetaByKey['drawer'],
                  accent: tokens.accent,
                  onTap: onTapDrawer,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _BgEntryTile(
                  label: '聊天背景',
                  subtitle: _describeUrl(prefs.customChatBackgroundUrl, '跟随立绘'),
                  imageUrl: prefs.customChatBackgroundUrl,
                  metaMap: prefs.backgroundMetaByKey['chat'],
                  accent: tokens.accent,
                  onTap: onTapChat,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 单行紧凑特效强度与 2.5D 立绘微呼吸精调微条（窄屏可横滑，零溢出）
          SingleChildScrollView(
            key: const Key('theme_effect_quick_bar'),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                Text(
                  '特效：',
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: tokens.secondaryText,
                  ),
                ),
                for (final lv in AmbientEffectLevel.values) ...[
                  Padding(
                    padding: const EdgeInsets.only(right: 5),
                    child: _MiniControlChip(
                      label: lv.label,
                      selected: prefs.effectLevel == lv,
                      accent: tokens.accent,
                      onTap: () => onSelectEffectLevel(lv),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                _MiniControlChip(
                  label: prefs.portraitBreathing ? '✨ 微呼吸开' : '微呼吸关',
                  selected: prefs.portraitBreathing,
                  accent: tokens.accent,
                  onTap: onToggleBreathing,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniControlChip extends StatelessWidget {
  const _MiniControlChip({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: TavernPressScale(
        pressedScale: 0.95,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
            decoration: BoxDecoration(
              color: selected
                  ? accent.withOpacityCompat(0.18)
                  : tokens.surfaceGlass,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected ? accent : tokens.glassBorder,
                width: 0.85,
              ),
            ),
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 12.0,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? accent : tokens.secondaryText,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BgEntryTile extends StatelessWidget {
  const _BgEntryTile({
    required this.label,
    required this.subtitle,
    required this.imageUrl,
    this.metaMap,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final String? imageUrl;
  final Map<String, dynamic>? metaMap;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanUrl = imageUrl?.trim() ?? '';
    final hasImg = cleanUrl.isNotEmpty;
    final mediaType = hasImg
        ? PortraitMediaTypeExt.inferFromUrl(cleanUrl)
        : PortraitMediaType.image;
    final meta = PortraitMediaMeta.fromJson(metaMap);
    final thumbUrl = hasImg
        ? meta.resolvePosterOrImageUrl(cleanUrl, mediaType)
        : null;

    Widget buildThumb() {
      if (!hasImg) {
        return Container(
          color: accent.withOpacityCompat(0.12),
          child: Icon(
            Icons.add_photo_alternate_outlined,
            size: 16,
            color: accent,
          ),
        );
      }
      if (thumbUrl != null && thumbUrl.isNotEmpty) {
        return TavernPortraitImage(
          source: thumbUrl,
          enableVideo: false,
          enableLive2d: false,
          alignment: Alignment.center,
        );
      }
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              accent.withOpacityCompat(0.82),
              accent.withOpacityCompat(0.45),
            ],
          ),
        ),
        alignment: Alignment.center,
        child: Icon(
          mediaType == PortraitMediaType.live2d
              ? Icons.auto_awesome_motion_rounded
              : Icons.play_circle_fill_rounded,
          size: 16,
          color: Colors.white,
        ),
      );
    }

    return TavernPressScale(
      pressedScale: 0.96,
      child: Material(
        color: tokens.surfaceGlass,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: hasImg ? accent.withOpacityCompat(0.45) : tokens.glassBorder,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: buildThumb(),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.4,
                    color: hasImg ? accent : tokens.secondaryText,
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

/// 桌面端装扮工坊单行紧凑自定义背景胶囊（柔和微描边 + 缩略图标 + 状态副标）
class _DesktopBgCompactPill extends StatefulWidget {
  const _DesktopBgCompactPill({
    required this.label,
    required this.subtitle,
    required this.imageUrl,
    this.metaMap,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final String? imageUrl;
  final Map<String, dynamic>? metaMap;
  final Color accent;
  final VoidCallback onTap;

  @override
  State<_DesktopBgCompactPill> createState() => _DesktopBgCompactPillState();
}

class _DesktopBgCompactPillState extends State<_DesktopBgCompactPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanUrl = widget.imageUrl?.trim() ?? '';
    final hasImg = cleanUrl.isNotEmpty;
    final mediaType = hasImg
        ? PortraitMediaTypeExt.inferFromUrl(cleanUrl)
        : PortraitMediaType.image;
    final meta = PortraitMediaMeta.fromJson(widget.metaMap);
    final thumbUrl = hasImg
        ? meta.resolvePosterOrImageUrl(cleanUrl, mediaType)
        : null;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4.5),
          decoration: BoxDecoration(
            color: _hovered
                ? widget.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.10)
                : tokens.scaffoldBg.withOpacityCompat(
                    tokens.isDark ? 0.40 : 0.60,
                  ),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: hasImg || _hovered
                  ? widget.accent.withOpacityCompat(0.38)
                  : tokens.glassBorder.withOpacityCompat(0.55),
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: hasImg && thumbUrl != null && thumbUrl.isNotEmpty
                      ? TavernPortraitImage(
                          source: thumbUrl,
                          enableVideo: false,
                          enableLive2d: false,
                          alignment: Alignment.center,
                        )
                      : Container(
                          color: widget.accent.withOpacityCompat(0.12),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.add_photo_alternate_outlined,
                            size: 13,
                            color: widget.accent,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 6.5),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 12.8,
                  fontWeight: FontWeight.w600,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(width: 4.5),
              Text(
                widget.subtitle,
                style: TextStyle(
                  fontSize: 11.6,
                  fontWeight: FontWeight.w400,
                  color: hasImg ? widget.accent : tokens.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
