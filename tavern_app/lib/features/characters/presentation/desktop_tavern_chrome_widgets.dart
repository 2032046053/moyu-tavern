part of 'desktop_tavern_shell.dart';

/// 桌面端全屏高清壁纸舞台（支持聚焦角色 16:9 横版大立绘自动联动 + 鼠标 3D 视差 + 2.5D 微呼吸 + 8 系电影级粒子）
class _DesktopCinemaBackdrop extends StatelessWidget {
  const _DesktopCinemaBackdrop({
    required this.preset,
    required this.customBackgroundUrl,
    required this.customBackgroundMeta,
    this.linkedWideBackdropUrl,
    this.linkedWideBackdropMeta,
    required this.dimOpacity,
    required this.effectLevel,
    required this.enableBreathing,
    required this.parallax,
  });

  final TavernThemePreset preset;
  final String? customBackgroundUrl;
  final Map<String, dynamic>? customBackgroundMeta;
  final String? linkedWideBackdropUrl;
  final PortraitMediaMeta? linkedWideBackdropMeta;
  final double dimOpacity;
  final AmbientEffectLevel effectLevel;
  final bool enableBreathing;
  final Offset parallax;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanCustom = customBackgroundUrl?.trim();
    final hasCustom = cleanCustom != null && cleanCustom.isNotEmpty;
    final cleanLinked = linkedWideBackdropUrl?.trim();
    final hasLinked = !hasCustom && cleanLinked != null && cleanLinked.isNotEmpty;

    if (!hasCustom && !hasLinked && !tokens.hasHomeHeroBanner) {
      return ColoredBox(color: tokens.scaffoldBg);
    }

    final String source;
    final PortraitMediaMeta? meta;
    if (hasCustom) {
      final upgraded = inferPairedWideMediaUrl(cleanCustom);
      source = upgraded ?? cleanCustom;
      meta = upgraded != null
          ? PortraitMediaMeta(
              mediaUrl: upgraded,
              posterUrl: inferPairedWidePosterUrl(upgraded) ?? '',
              format: PortraitMediaTypeExt.inferFormatFromUrl(upgraded),
              loop: true,
              muted: true,
            )
          : (customBackgroundMeta != null && customBackgroundMeta!.isNotEmpty
              ? PortraitMediaMeta.fromJson(customBackgroundMeta)
              : PortraitMediaMeta(mediaUrl: cleanCustom));
    } else if (hasLinked) {
      source = cleanLinked;
      meta = linkedWideBackdropMeta;
    } else {
      source = preset.wallpaperAssetFor(isWide: true);
      meta = null;
    }
    final isDynamic = PortraitMediaTypeExt.inferFromUrl(source).isDynamic;
    final useWideDynamicStage =
        TavernPortraitImage.isBuiltInPortraitDynamic(source);

    Widget bgMedia = useWideDynamicStage
        ? WideDynamicPortraitStage(
            animatedSource: source,
            portraitAlignment: const Alignment(-0.04, 0.0),
            parallax: parallax,
            blurSigma: 26.0,
            backdropDim: tokens.isDark ? 0.22 : 0.08,
          )
        : TavernPortraitImage(
            source: source,
            portraitMeta: meta,
            enableVideo: true,
            enableLive2d: true,
            interactive: false,
            maxDecodeWidth: isDynamic ? null : 2560,
            alignment: (hasCustom || hasLinked)
                ? Alignment.center
                : preset.wallpaperAlignment,
            fit: BoxFit.cover,
          );

    if (enableBreathing && !isDynamic) {
      bgMedia = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.03,
        maxOffsetY: 3.5,
        child: bgMedia,
      );
    }

    if (!useWideDynamicStage) {
      bgMedia = AnimatedContainer(
        duration: desktopResizingNotifier.value
            ? Duration.zero
            : const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        transform: Matrix4.identity()
          ..translateByDouble(-parallax.dx * 10.0, -parallax.dy * 7.0, 0.0, 1.0)
          ..scaleByDouble(1.038, 1.038, 1.0, 1.0),
        transformAlignment: Alignment.center,
        child: bgMedia,
      );
    }

    final veilAlphaTop = tokens.isDark
        ? (dimOpacity * 0.45).clamp(0.10, 0.56)
        : (dimOpacity * 0.55).clamp(0.14, 0.62);
    final veilAlphaBottom = tokens.isDark
        ? (dimOpacity * 0.78).clamp(0.18, 0.72)
        : (dimOpacity * 0.85).clamp(0.22, 0.74);

    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 520),
          color: tokens.scaffoldBg,
        ),
        // 电影级背景溶图过渡（切换主题时丝滑淡入，彻底告别硬切跳变）
        RepaintBoundary(
          child: ClipRect(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 680),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: SizedBox.expand(
                key: ValueKey('desktop_bg_${preset.name}_$source'),
                child: bgMedia,
              ),
            ),
          ),
        ),
        // 桌面宽屏专属呼吸极光环境光云
        DesktopCinemaAmbientAurora(
          primaryColor: tokens.accent,
          secondaryColor: tokens.secondaryAccent,
          isDark: tokens.isDark,
          effectLevel: effectLevel,
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tokens.scaffoldBg.withOpacityCompat(veilAlphaTop),
                  tokens.scaffoldBg.withOpacityCompat(veilAlphaBottom),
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
            particleCount: 28,
            isDark: tokens.isDark,
            level: effectLevel,
          ),
      ],
    );
  }
}

/// 桌面端左翼悬浮琉璃导航侧栏
class _DesktopNavRail extends StatelessWidget {
  const _DesktopNavRail({
    required this.collapsed,
    required this.activeTabIndex,
    this.companionCount = 0,
    required this.user,
    required this.prefs,
    required this.onToggleCollapse,
    required this.onSelectTab,
    required this.onOpenProfile,
    required this.onCycleStatus,
    required this.onOpenCommunity,
    required this.onOpen2fa,
    required this.onLogout,
  });

  final bool collapsed;
  final int activeTabIndex;
  final int companionCount;
  final TavernUser? user;
  final UiPreferences prefs;
  final VoidCallback onToggleCollapse;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenProfile;
  final VoidCallback onCycleStatus;
  final VoidCallback onOpenCommunity;
  final VoidCallback onOpen2fa;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final railRadius = BorderRadius.circular(isWindowsDesktopApp ? 18 : 24);
    final railBorderColor = isWindowsDesktopApp
        ? (tokens.isDark
            ? Colors.white.withOpacityCompat(0.10)
            : Colors.white.withOpacityCompat(0.75))
        : tokens.accent.withOpacityCompat(tokens.isDark ? 0.34 : 0.28);

    final railGlass = GlassSurface(
      blur: isWindowsDesktopApp ? 8.0 : (prefs.glassBlur + 6).clamp(14.0, 24.0),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark
            ? (isWindowsDesktopApp ? 0.74 : 0.78)
            : (isWindowsDesktopApp ? 0.79 : 0.84),
      ),
      borderColor: railBorderColor,
      borderRadius: railRadius,
      boxShadow: [
        BoxShadow(
          color: Colors.black.withOpacityCompat(
            tokens.isDark
                ? (isWindowsDesktopApp ? 0.24 : 0.36)
                : (isWindowsDesktopApp ? 0.055 : 0.10),
          ),
          blurRadius: isWindowsDesktopApp ? 20 : 28,
          offset: Offset(0, isWindowsDesktopApp ? 6 : 10),
        ),
      ],
      child: LayoutBuilder(
        builder: (context, railBox) {
          // 在 68/78px <-> 222/238px 动画插值过渡帧中，宽度未到 186px 时保持紧凑图标态，彻底消除侧栏展开瞬态溢出
          final collapsed = this.collapsed || railBox.maxWidth < 186;
          return Column(
          children: [
            // 1. 顶部品牌标与折叠按钮（Windows 原生客户端已在 40px 融合顶栏展示品牌，不再重复占位，腾出垂直空间一屏全览菜单）
            if (!isWindowsDesktopApp)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  collapsed ? 10 : 14,
                  14,
                  collapsed ? 10 : 10,
                  10,
                ),
                child: Row(
                  mainAxisAlignment: collapsed
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: [
                    MouseRegion(
                      cursor: collapsed
                          ? SystemMouseCursors.click
                          : SystemMouseCursors.basic,
                      child: GestureDetector(
                        onTap: collapsed ? onToggleCollapse : null,
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: tokens.accent.withOpacityCompat(0.55),
                              width: 1.3,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: tokens.accent.withOpacityCompat(0.32),
                                blurRadius: 14,
                              ),
                            ],
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image.asset(
                            prefs.appIconStyle.previewAsset,
                            fit: BoxFit.cover,
                            cacheWidth: (44 * MediaQuery.devicePixelRatioOf(context)).round(),
                            filterQuality: FilterQuality.medium,
                          ),
                        ),
                      ),
                    ),
                    if (!collapsed) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '墨屿酒馆',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w900,
                                color: tokens.primaryText,
                                letterSpacing: 0.6,
                              ),
                            ),
                            Text(
                              'DESKTOP STUDIO',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 10.6,
                                fontWeight: FontWeight.w800,
                                color: tokens.accent,
                                letterSpacing: 1.0,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '折叠侧栏',
                        visualDensity: VisualDensity.compact,
                        onPressed: onToggleCollapse,
                        icon: Icon(
                          Icons.keyboard_double_arrow_left_rounded,
                          size: 18,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
              )
            else
              const SizedBox(height: 10),

            // 2. 玩家名片琉璃卡（头像挂件 + 昵称 + 在线状态 + 钱包余额直达；Windows 端右上角集成折叠按钮）
            Padding(
              padding: EdgeInsets.symmetric(horizontal: collapsed ? 8 : 10),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: onOpenProfile,
                  child: Container(
                  padding: EdgeInsets.all(collapsed ? 6 : 9),
                  decoration: BoxDecoration(
                    color: tokens.accent.withOpacityCompat(
                      tokens.isDark ? 0.10 : 0.06,
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: tokens.accent.withOpacityCompat(
                        isWindowsDesktopApp ? 0.16 : 0.26,
                      ),
                      width: 0.75,
                    ),
                  ),
                  child: collapsed
                      ? Center(
                          child: TavernUserAvatar(
                            source: user?.avatarUrl,
                            fallbackText: user?.nickname ?? '旅',
                            accentColor: tokens.accent,
                            radius: 17,
                            frameStyle: prefs.preset.frameStyle,
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                TavernUserAvatar(
                                  source: user?.avatarUrl,
                                  fallbackText: user?.nickname ?? '旅',
                                  accentColor: tokens.accent,
                                  radius: 17,
                                  frameStyle: prefs.preset.frameStyle,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        user?.nickname ?? '旅人',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.4,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.15,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      Tooltip(
                                        message: '点击切换在线状态',
                                        child: MouseRegion(
                                          cursor: SystemMouseCursors.click,
                                          child: GestureDetector(
                                            onTap: onCycleStatus,
                                            child: Row(
                                              children: [
                                                const Icon(
                                                  Icons.circle,
                                                  size: 6.5,
                                                  color: Color(0xFF4ADE80),
                                                ),
                                                const SizedBox(width: 4),
                                                Expanded(
                                                  child: Text(
                                                    user?.statusText ?? '在线 · 墨屿酒馆',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 11.8,
                                                      color: tokens.secondaryText,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (isWindowsDesktopApp)
                                  Tooltip(
                                    message: '折叠侧栏 (Alt+B)',
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: onToggleCollapse,
                                      child: Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: Icon(
                                          Icons.keyboard_double_arrow_left_rounded,
                                          size: 16.5,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: '查看钱包余额与消费账单',
                                    child: Material(
                                      color: tokens.surfaceElevated
                                          .withOpacityCompat(0.85),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        side: BorderSide(
                                          color: tokens.glassBorder,
                                        ),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () => context.push('/wallet'),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 4,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons
                                                    .account_balance_wallet_rounded,
                                                size: 13,
                                                color: tokens.accent,
                                              ),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  '¥${(user?.walletBalance ?? 0).toStringAsFixed(2)}',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12.2,
                                                    fontWeight: FontWeight.w700,
                                                    color: tokens.primaryText,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                GarbSerialBadge(
                                  preset: prefs.preset,
                                  compact: true,
                                  mini: true,
                                ),
                              ],
                            ),
                          ],
                        ),
                ),
                ),
              ),
            ),

            SizedBox(height: isWindowsDesktopApp ? 6 : 12),

            // 3. 主导航列表（全部采用零字体依赖的 TavernVectorIcon；Windows 桌面原生端启用三大分组舰桥）
            Expanded(
              child: ListView(
                padding: EdgeInsets.symmetric(horizontal: collapsed ? 8 : 10),
                children: [
                  if (isWindowsDesktopApp)
                    DesktopRailSectionHeader(
                      eyebrow: 'THEATER',
                      label: '剧场',
                      collapsed: collapsed,
                    ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_hall'),
                    glyph: TavernVectorGlyph.hall,
                    iconKey: const Key('desktop_rail_icon_hall'),
                    label: '酒馆大厅',
                    selected: activeTabIndex == 0,
                    collapsed: collapsed,
                    onTap: () => onSelectTab(0),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_companion'),
                    glyph: TavernVectorGlyph.companion,
                    iconKey: const Key('desktop_rail_icon_companion'),
                    label: '伴侣好友',
                    badge: companionCount > 0 ? '$companionCount' : null,
                    selected: activeTabIndex == 3,
                    collapsed: collapsed,
                    onTap: () => onSelectTab(3),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_worldbook'),
                    glyph: TavernVectorGlyph.worldbook,
                    iconKey: const Key('desktop_rail_icon_worldbook'),
                    label: '世界书库',
                    selected: activeTabIndex == 1,
                    collapsed: collapsed,
                    onTap: () => onSelectTab(1),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_garb'),
                    glyph: TavernVectorGlyph.garb,
                    iconKey: const Key('desktop_rail_icon_garb'),
                    label: '个性装扮',
                    badge: '${TavernThemePreset.values.length}套',
                    selected: activeTabIndex == 2,
                    collapsed: collapsed,
                    onTap: () => onSelectTab(2),
                  ),
                  if (isWindowsDesktopApp)
                    DesktopRailSectionHeader(
                      eyebrow: 'STUDIO',
                      label: '工坊',
                      collapsed: collapsed,
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 8,
                        horizontal: 6,
                      ),
                      child: Divider(
                        height: 1,
                        color: tokens.glassBorder,
                      ),
                    ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_fun_hub'),
                    glyph: TavernVectorGlyph.hall,
                    customIcon: Icons.sports_esports_rounded,
                    iconKey: const Key('desktop_rail_icon_fun_hub'),
                    label: '墨屿游乐厅',
                    badge: '7玩法',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/fun-hub'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_workshop'),
                    glyph: TavernVectorGlyph.workshop,
                    iconKey: const Key('desktop_rail_icon_workshop'),
                    label: '角色工坊',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/create-tavern'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_preset'),
                    glyph: TavernVectorGlyph.preset,
                    iconKey: const Key('desktop_rail_icon_preset'),
                    label: '提示词预设',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/presets'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_plugins'),
                    glyph: TavernVectorGlyph.shield,
                    iconKey: const Key('desktop_rail_icon_plugins'),
                    label: '扩展插件',
                    badge: 'ST兼容',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/plugins'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_model_hub'),
                    glyph: TavernVectorGlyph.modelHub,
                    iconKey: const Key('desktop_rail_icon_model_hub'),
                    label: '模型与语音',
                    badge: (user?.enabledSavedLlmModels.isNotEmpty ?? false)
                        ? '${user!.enabledSavedLlmModels.length}启'
                        : null,
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/model-hub'),
                  ),
                  if (isWindowsDesktopApp)
                    DesktopRailSectionHeader(
                      eyebrow: 'SYSTEM',
                      label: '账户',
                      collapsed: collapsed,
                    ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_wallet'),
                    glyph: TavernVectorGlyph.wallet,
                    iconKey: const Key('desktop_rail_icon_wallet'),
                    label: '钱包与账单',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/wallet'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_settings'),
                    glyph: TavernVectorGlyph.settings,
                    iconKey: const Key('desktop_rail_icon_settings'),
                    label: '外观与设置',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/settings'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_guide'),
                    glyph: TavernVectorGlyph.guide,
                    iconKey: const Key('desktop_rail_icon_guide'),
                    label: '新手指南',
                    selected: false,
                    collapsed: collapsed,
                    onTap: () => context.push('/guide'),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_community'),
                    glyph: TavernVectorGlyph.community,
                    iconKey: const Key('desktop_rail_icon_community'),
                    label: '站长交流群',
                    selected: false,
                    collapsed: collapsed,
                    onTap: onOpenCommunity,
                  ),
                  if (!isWindowsDesktopApp)
                    _RailNavButton(
                      key: const Key('desktop_rail_nav_download'),
                      glyph: TavernVectorGlyph.download,
                      iconKey: const Key('desktop_rail_icon_download'),
                      label: '下载客户端',
                      badge: 'Win/APK',
                      selected: false,
                      collapsed: collapsed,
                      onTap: () => showClientDownloadSheet(context),
                    ),
                ],
              ),
            ),

            // 4. 底部安全与登出区（Windows 桌面原生端附带全屏剧场切换按钮）
            Padding(
              padding: EdgeInsets.fromLTRB(
                collapsed ? 8 : 10,
                6,
                collapsed ? 8 : 10,
                12,
              ),
              child: collapsed
                  ? Column(
                      children: [
                        if (isWindowsDesktopApp)
                          ValueListenableBuilder<bool>(
                            valueListenable: desktopFullscreenNotifier,
                            builder: (context, isFull, _) => IconButton(
                              key: const Key('desktop_rail_fullscreen_btn'),
                              tooltip: isFull
                                  ? '退出全屏 (F11 / Esc)'
                                  : '无边框全屏剧场 (F11)',
                              onPressed: toggleDesktopFullscreen,
                              icon: TavernVectorIcon(
                                TavernVectorGlyph.fullscreen,
                                size: 17,
                                color: isFull
                                    ? tokens.accent
                                    : tokens.secondaryText,
                              ),
                            ),
                          ),
                        IconButton(
                          tooltip: '展开侧栏',
                          onPressed: onToggleCollapse,
                          icon: Icon(
                            Icons.keyboard_double_arrow_right_rounded,
                            size: 19,
                            color: tokens.secondaryText,
                          ),
                        ),
                        IconButton(
                          tooltip: '切换账号 / 退出',
                          onPressed: onLogout,
                          icon: TavernVectorIcon(
                            TavernVectorGlyph.logout,
                            size: 17,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        if (isWindowsDesktopApp) ...[
                          ValueListenableBuilder<bool>(
                            valueListenable: desktopFullscreenNotifier,
                            builder: (context, isFull, _) => Tooltip(
                              message: isFull
                                  ? '退出全屏 (Esc)'
                                  : '无边框全屏剧场 (F11)',
                              child: OutlinedButton(
                                key: const Key('desktop_rail_fullscreen_btn'),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(38, 34),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 7,
                                  ),
                                  side: BorderSide(
                                    color: isFull
                                        ? tokens.accent.withOpacityCompat(0.65)
                                        : tokens.glassBorder,
                                  ),
                                  backgroundColor: isFull
                                      ? tokens.accent.withOpacityCompat(0.12)
                                      : null,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(11),
                                  ),
                                ),
                                onPressed: toggleDesktopFullscreen,
                                child: TavernVectorIcon(
                                  TavernVectorGlyph.fullscreen,
                                  size: 14.5,
                                  color: isFull
                                      ? tokens.accent
                                      : tokens.secondaryText,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 7,
                              ),
                              side: BorderSide(color: tokens.glassBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: onOpen2fa,
                            icon: TavernVectorIcon(
                              TavernVectorGlyph.shield,
                              size: 14,
                              color: user?.twoFactorEnabled == true
                                  ? const Color(0xFF22C55E)
                                  : tokens.secondaryText,
                            ),
                            label: Text(
                              user?.twoFactorEnabled == true ? '2FA' : '安全',
                              style: TextStyle(
                                fontSize: 12.2,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 7,
                              ),
                              side: BorderSide(color: tokens.glassBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: onLogout,
                            icon: TavernVectorIcon(
                              TavernVectorGlyph.logout,
                              size: 14,
                              color: tokens.secondaryText,
                            ),
                            label: Text(
                              '退出',
                              style: TextStyle(
                                fontSize: 12.2,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        );
          },
        ),
      );

    return AnimatedContainer(
      duration: desktopResizingNotifier.value
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: collapsed
          ? (isWindowsDesktopApp ? 68 : 78)
          : (isWindowsDesktopApp ? 222 : 238),
      child: isWindowsDesktopApp
          ? railGlass
          : DesktopPrismaticRim(
              primaryColor: tokens.accent,
              secondaryColor: tokens.secondaryAccent,
              borderRadius: railRadius,
              child: railGlass,
            ),
    );
  }
}

class _RailNavButton extends StatefulWidget {
  const _RailNavButton({
    super.key,
    required this.glyph,
    this.customIcon,
    this.iconKey,
    required this.label,
    required this.selected,
    required this.collapsed,
    required this.onTap,
    this.badge,
  });

  final TavernVectorGlyph glyph;
  final IconData? customIcon;
  final Key? iconKey;
  final String label;
  final bool selected;
  final bool collapsed;
  final VoidCallback onTap;
  final String? badge;

  @override
  State<_RailNavButton> createState() => _RailNavButtonState();
}

class _RailNavButtonState extends State<_RailNavButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final activeColor = tokens.accent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Tooltip(
          message: widget.collapsed ? widget.label : '',
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 170),
            margin: EdgeInsets.only(bottom: isWindowsDesktopApp ? 3 : 5),
            padding: EdgeInsets.symmetric(
              horizontal: widget.collapsed ? 0 : 12,
              vertical: isWindowsDesktopApp ? 7.5 : 10,
            ),
            decoration: BoxDecoration(
              gradient: widget.selected
                  ? LinearGradient(
                      colors: [
                        activeColor.withOpacityCompat(0.24),
                        tokens.secondaryAccent.withOpacityCompat(0.10),
                      ],
                    )
                  : null,
              color: !widget.selected && _hovered
                  ? activeColor.withOpacityCompat(0.09)
                  : null,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: widget.selected
                    ? activeColor.withOpacityCompat(
                        isWindowsDesktopApp ? 0.28 : 0.45,
                      )
                    : Colors.transparent,
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisAlignment: widget.collapsed
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                if (widget.selected && !widget.collapsed) ...[
                  Container(
                    width: 3.5,
                    height: 16,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [activeColor, tokens.secondaryAccent],
                      ),
                    ),
                  ),
                ],
                if (widget.customIcon != null)
                  Icon(
                    widget.customIcon,
                    key: widget.iconKey,
                    size: 19,
                    color: widget.selected || _hovered
                        ? activeColor
                        : tokens.secondaryText,
                  )
                else
                  TavernVectorIcon(
                    widget.glyph,
                    key: widget.iconKey,
                    size: 19,
                    color: widget.selected || _hovered
                        ? activeColor
                        : tokens.secondaryText,
                  ),
                if (!widget.collapsed) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isWindowsDesktopApp ? 13.0 : 13.5,
                        fontWeight:
                            widget.selected ? FontWeight.w700 : FontWeight.w500,
                        letterSpacing: 0.15,
                        color: widget.selected
                            ? tokens.primaryText
                            : tokens.secondaryText,
                      ),
                    ),
                  ),
                  if (widget.badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: activeColor.withOpacityCompat(0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        widget.badge!,
                        style: TextStyle(
                          fontSize: 10.8,
                          fontWeight: FontWeight.w700,
                          color: activeColor,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面端顶部悬浮极光琉璃指挥控制栏
class _DesktopTopCommandBar extends StatelessWidget {
  const _DesktopTopCommandBar({
    required this.activeTabIndex,
    required this.greeting,
    required this.characterCount,
    this.companionCount = 0,
    required this.ownedBookCount,
    required this.prefs,
    required this.searchController,
    required this.searchQuery,
    required this.importingCard,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.onCycleEffect,
    required this.onCycleTheme,
    required this.onOpenCustomBg,
    required this.onImportCard,
    required this.onCreateCharacter,
  });

  final int activeTabIndex;
  final String greeting;
  final int characterCount;
  final int companionCount;
  final int ownedBookCount;
  final UiPreferences prefs;
  final TextEditingController searchController;
  final String searchQuery;
  final bool importingCard;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final VoidCallback onCycleEffect;
  final VoidCallback onCycleTheme;
  final VoidCallback onOpenCustomBg;
  final VoidCallback onImportCard;
  final VoidCallback onCreateCharacter;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final (String title, String sub) = switch (activeTabIndex) {
      1 => ('世界书库 · 设定集广场', '当前账号已领取 $ownedBookCount 本设定集 · 免费下载即可在任意聊天室挂载'),
      2 => ('个性装扮工坊', '当前装扮：${prefs.preset.fullTitle} · ${prefs.preset.effectBadgeLabel}'),
      3 => ('伴侣好友 · 日常私聊', '已相识 $companionCount 位日常伴侣 · 自动继承酒馆剧情记忆与关系状态'),
      _ => ('墨屿酒馆大厅', '$greeting · 书架共有 $characterCount 位旅伴静候对话'),
    };

    final barRadius = BorderRadius.circular(isWindowsDesktopApp ? 16 : 20);
    final barGlass = GlassSurface(
      blur: isWindowsDesktopApp ? 8.0 : (prefs.glassBlur + 4).clamp(12.0, 22.0),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark
            ? (isWindowsDesktopApp ? 0.74 : 0.78)
            : (isWindowsDesktopApp ? 0.80 : 0.86),
      ),
      borderColor: isWindowsDesktopApp
          ? (tokens.isDark
              ? Colors.white.withOpacityCompat(0.10)
              : Colors.white.withOpacityCompat(0.75))
          : tokens.glassBorder,
      borderRadius: barRadius,
      padding: EdgeInsets.symmetric(
        horizontal: isWindowsDesktopApp ? 16 : 18,
        vertical: isWindowsDesktopApp ? 7.5 : 10,
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withOpacityCompat(
            tokens.isDark
                ? (isWindowsDesktopApp ? 0.16 : 0.24)
                : (isWindowsDesktopApp ? 0.04 : 0.06),
          ),
          blurRadius: isWindowsDesktopApp ? 14 : 18,
          offset: Offset(0, isWindowsDesktopApp ? 4 : 6),
        ),
      ],
      child: LayoutBuilder(
        builder: (context, barBox) {
          final barW = barBox.maxWidth;
          final isTight = barW < 920;
          final isUltraTight = barW < 760;
          final searchMaxW = isUltraTight ? 132.0 : (isTight ? 182.0 : 270.0);

          return Row(
            children: [
              // 左侧模块大标题
              Expanded(
                flex: isTight ? 3 : 4,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isTight ? 15.2 : 16.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.4,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),

              // 中部搜索栏（仅酒馆大厅直出，世界书库自带搜索栏）
              if (activeTabIndex == 0) ...[
                SizedBox(width: isTight ? 8 : 14),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: searchMaxW),
                  child: Container(
                    height: 36,
                    padding: EdgeInsets.symmetric(
                      horizontal: isTight ? 9 : 12,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.scaffoldBg.withOpacityCompat(
                        tokens.isDark ? 0.55 : 0.75,
                      ),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.search_rounded,
                          size: 16,
                          color: tokens.secondaryText,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: TextField(
                            controller: searchController,
                            onChanged: onSearchChanged,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.primaryText,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: isTight ? '搜索角色…' : '搜索角色、场景或标签…',
                              hintStyle: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText
                                    .withOpacityCompat(0.75),
                              ),
                              border: InputBorder.none,
                            ),
                          ),
                        ),
                        if (searchQuery.isNotEmpty)
                          Tooltip(
                            message: '清空搜索',
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: onClearSearch,
                                child: Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Icon(
                                    Icons.cancel_rounded,
                                    size: 15,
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
              ],

              SizedBox(width: isTight ? 8 : 12),

              // 右侧高定控制按钮组（平板横屏自动紧凑防溢出）
              _TopQuickPill(
                icon: Icons.blur_on_rounded,
                label: '特效:${prefs.effectLevel.label}',
                compactIconOnly: isTight,
                onTap: onCycleEffect,
              ),
              const SizedBox(width: 6),
              _TopQuickPill(
                icon: Icons.wallpaper_rounded,
                label: '背景',
                compactIconOnly: isTight,
                onTap: onOpenCustomBg,
              ),
              const SizedBox(width: 6),
              _TopQuickPill(
                icon: Icons.auto_awesome_rounded,
                label: prefs.preset.label,
                compactIconOnly: isUltraTight,
                maxLabelWidth: isTight ? 68 : 116,
                highlighted: true,
                onTap: onCycleTheme,
              ),
              SizedBox(width: isTight ? 6 : 9),
              if (isUltraTight)
                Tooltip(
                  message: '导入角色卡 (PNG / JSON)',
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: tokens.primaryText,
                      side: BorderSide(color: tokens.glassBorder),
                      minimumSize: const Size(38, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: importingCard ? null : onImportCard,
                    child: importingCard
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: tokens.accent,
                            ),
                          )
                        : Icon(
                            Icons.file_upload_outlined,
                            size: 16,
                            color: tokens.accent,
                          ),
                  ),
                )
              else
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.primaryText,
                    side: BorderSide(color: tokens.glassBorder),
                    padding: EdgeInsets.symmetric(
                      horizontal: isTight ? 9 : 11,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: importingCard ? null : onImportCard,
                  icon: importingCard
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: tokens.accent,
                          ),
                        )
                      : Icon(
                          Icons.file_upload_outlined,
                          size: 16,
                          color: tokens.accent,
                        ),
                  label: const Text(
                    '导入卡',
                    style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700),
                  ),
                ),
              const SizedBox(width: 6),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accent,
                  foregroundColor: Colors.white,
                  padding: EdgeInsets.symmetric(
                    horizontal: isTight ? 10 : 14,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: onCreateCharacter,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: Text(
                  isUltraTight ? '新建' : '新建角色',
                  style: const TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.15,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );

    if (isWindowsDesktopApp) {
      return barGlass;
    }
    return DesktopPrismaticRim(
      primaryColor: tokens.accent,
      secondaryColor: tokens.secondaryAccent,
      borderRadius: barRadius,
      child: barGlass,
    );
  }
}

class _TopQuickPill extends StatefulWidget {
  const _TopQuickPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
    this.compactIconOnly = false,
    this.maxLabelWidth = 116,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlighted;
  final bool compactIconOnly;
  final double maxLabelWidth;

  @override
  State<_TopQuickPill> createState() => _TopQuickPillState();
}

class _TopQuickPillState extends State<_TopQuickPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final active = widget.highlighted || _hovered;
    return Tooltip(
      message: widget.compactIconOnly ? widget.label : '',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: TavernPressScale(
          pressedScale: 0.95,
          child: GestureDetector(
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              transform: Matrix4.identity()
                ..translateByDouble(0.0, _hovered ? -1.4 : 0.0, 0.0, 1.0),
              padding: EdgeInsets.symmetric(
                horizontal: widget.compactIconOnly ? 9 : 10,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                color: active
                    ? tokens.accent.withOpacityCompat(_hovered ? 0.22 : 0.15)
                    : tokens.surfaceGlass,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: active
                      ? tokens.accent.withOpacityCompat(_hovered ? 0.68 : 0.45)
                      : tokens.glassBorder,
                ),
                boxShadow: _hovered
                    ? [
                        BoxShadow(
                          color: tokens.accent.withOpacityCompat(0.24),
                          blurRadius: 12,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, size: 14.5, color: tokens.accent),
                  if (!widget.compactIconOnly) ...[
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: widget.maxLabelWidth),
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

