part of 'desktop_chat_stage.dart';

/// 桌面端独占：纯享立绘写真欣赏模式（支持一键切换「16:9 横版满屏大背景」与「9:16 竖版立绘精装殿堂」）
class _DesktopPurePortraitShowcase extends StatefulWidget {
  const _DesktopPurePortraitShowcase({
    super.key,
    required this.character,
    required this.latestStatus,
    required this.isGenerating,
    required this.enableBreathing,
    required this.hasWideBackdrop,
    required this.live2dController,
    required this.onImportPortrait,
    required this.onOpenThemeWorkshop,
    required this.onExitShowcase,
  });

  final CharacterCardModel character;
  final CharacterStatusData? latestStatus;
  final bool isGenerating;
  final bool enableBreathing;
  final bool hasWideBackdrop;
  final TavernLive2dController live2dController;
  final VoidCallback onImportPortrait;
  final VoidCallback onOpenThemeWorkshop;
  final VoidCallback onExitShowcase;

  @override
  State<_DesktopPurePortraitShowcase> createState() =>
      _DesktopPurePortraitShowcaseState();
}

class _DesktopPurePortraitShowcaseState
    extends State<_DesktopPurePortraitShowcase> {
  late bool _wideFullscreenView;

  @override
  void initState() {
    super.initState();
    // 具备配对 16:9 横版大立绘时，默认直出 0 遮挡满屏横版全景，一键可切换回居中 9:16 竖版精装殿堂
    _wideFullscreenView = widget.hasWideBackdrop;
  }

  @override
  Widget build(BuildContext context) {
    final character = widget.character;
    final latestStatus = widget.latestStatus;
    final isGenerating = widget.isGenerating;
    final enableBreathing = widget.enableBreathing;
    final tokens = context.tavernTokens;
    final activeType = character.effectivePortraitType;
    final isDynamic = activeType.isDynamic;
    final size = MediaQuery.sizeOf(context);
    final stageW = (size.height * 0.66).clamp(380.0, 620.0);

    Widget portrait = TavernPortraitImage(
      source: character.verticalPortraitSource ??
          TavernPortraitImage.seraphinaPortrait,
      portraitType: activeType,
      portraitMeta: character.verticalPortraitMeta,
      enableVideo: true,
      enableLive2d: true,
      interactive: character.verticalPortraitMeta.interactive,
      maxDecodeWidth: isDynamic ? null : 2560,
      live2dController: widget.live2dController,
      alignment: const Alignment(0, -0.25),
      fallbackColors: character.themeColors,
    );

    if (enableBreathing && !isDynamic) {
      portrait = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.032,
        maxOffsetY: 3.5,
        child: portrait,
      );
    }

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 竖版模式：居中无遮挡 9:16 精装殿堂；横版全景模式：0 遮挡直接欣赏背后 16:9 全屏横版大立绘
          if (!_wideFullscreenView)
            Center(
              child: SizedBox(
                width: stageW,
                height: double.infinity,
                child: DesktopPrismaticRim(
                  primaryColor: character.accentColor,
                  secondaryColor: tokens.secondaryAccent,
                  activeGlow: true,
                  borderRadius: BorderRadius.circular(28),
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: character.accentColor.withOpacityCompat(0.55),
                        width: 1.4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: character.accentColor.withOpacityCompat(0.32),
                          blurRadius: 42,
                          offset: const Offset(0, 14),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: portrait,
                  ),
                ),
              ),
            ),
          // 右下角极简琉璃浮岛控制条
          Positioned(
            right: 8,
            bottom: 8,
            child: DesktopPrismaticRim(
              primaryColor: character.accentColor,
              secondaryColor: tokens.secondaryAccent,
              borderRadius: BorderRadius.circular(20),
              child: GlassSurface(
                blur: 20,
                color: Colors.black.withOpacityCompat(0.62),
                borderColor: Colors.white.withOpacityCompat(0.22),
                borderRadius: BorderRadius.circular(20),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              character.name,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                              ),
                            ),
                            if (isGenerating) ...[
                              const SizedBox(width: 6),
                              Text(
                                '✦ 回应中',
                                style: TextStyle(
                                  fontSize: 12.0,
                                  fontWeight: FontWeight.w700,
                                  color: character.accentColor,
                                ),
                              ),
                            ],
                          ],
                        ),
                        Text(
                          _wideFullscreenView
                              ? '16:9 横版大背景纯享 · 按 Esc 或 Alt+H 返回'
                              : (latestStatus?.mood.isNotEmpty == true
                                  ? '9:16 竖版立绘纯享 · ${latestStatus!.mood}'
                                  : '9:16 竖版立绘纯享 · 按 Esc 或 Alt+H 返回'),
                          style: TextStyle(
                            fontSize: 12.4,
                            color: Colors.white.withOpacityCompat(0.80),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 12),
                    if (widget.hasWideBackdrop) ...[
                      OutlinedButton.icon(
                        key: const Key('desktop_pure_toggle_wide_btn'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: character.accentColor.withOpacityCompat(0.6),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          setState(
                            () => _wideFullscreenView = !_wideFullscreenView,
                          );
                        },
                        icon: Icon(
                          _wideFullscreenView
                              ? Icons.portrait_rounded
                              : Icons.aspect_ratio_rounded,
                          size: 15,
                          color: character.accentColor,
                        ),
                        label: Text(
                          _wideFullscreenView ? '切9:16竖版' : '切16:9横版',
                          style: const TextStyle(
                            fontSize: 12.4,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    IconButton(
                      tooltip: '更换动态立绘 / Live2D',
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onImportPortrait,
                      icon: Icon(
                        Icons.auto_awesome_motion_rounded,
                        size: 18,
                        color: character.accentColor,
                      ),
                    ),
                    IconButton(
                      tooltip: '高定风格工坊（Alt+P）',
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onOpenThemeWorkshop,
                      icon: Icon(
                        Icons.palette_outlined,
                        size: 18,
                        color: tokens.secondaryAccent,
                      ),
                    ),
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      key: const Key('desktop_exit_pure_portrait_btn'),
                      style: FilledButton.styleFrom(
                        backgroundColor: character.accentColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: widget.onExitShowcase,
                      icon: const Icon(Icons.visibility_rounded, size: 16),
                      label: const Text(
                        '返回对话',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w800,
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
    );
  }
}

/// 桌面端聊天室全局环境氛围底衬（双比例 16:9 横版自动联动 + 电影溶图转场 + 鼠标 3D 视差 + 清透低遮罩）
class _DesktopChatEnvironmentBackdrop extends StatelessWidget {
  const _DesktopChatEnvironmentBackdrop({
    super.key,
    required this.preset,
    required this.character,
    required this.resolvedBackdropUrl,
    required this.resolvedBackdropMeta,
    required this.dimOpacity,
    required this.crystalMode,
    required this.effectLevel,
    this.ambientEffectOverride,
    required this.enableBreathing,
    this.parallax = Offset.zero,
  });

  final TavernThemePreset preset;
  final CharacterCardModel character;
  final String? resolvedBackdropUrl;
  final PortraitMediaMeta? resolvedBackdropMeta;
  final double dimOpacity;
  final bool crystalMode;
  final AmbientEffectLevel effectLevel;
  final ThemeAmbientEffectType? ambientEffectOverride;
  final bool enableBreathing;
  final Offset parallax;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanCustom = resolvedBackdropUrl?.trim();
    final hasCustom = cleanCustom != null && cleanCustom.isNotEmpty;
    final source =
        hasCustom ? cleanCustom : preset.wallpaperAssetFor(isWide: true);
    final meta = hasCustom ? resolvedBackdropMeta : null;
    final isDynamic = PortraitMediaTypeExt.inferFromUrl(source).isDynamic;
    final useWideDynamicStage =
        TavernPortraitImage.isBuiltInPortraitDynamic(source);

    if (!hasCustom && !tokens.hasHomeHeroBanner) {
      return ColoredBox(color: tokens.scaffoldBg);
    }

    Widget bg = useWideDynamicStage
        ? WideDynamicPortraitStage(
            animatedSource: source,
            portraitAlignment: const Alignment(0.0, 0.0),
            blurSigma: 26.0,
            backdropDim: tokens.isDark ? 0.20 : 0.08,
          )
        : TavernPortraitImage(
            source: source,
            portraitMeta: meta,
            enableVideo: true,
            enableLive2d: false,
            interactive: false,
            maxDecodeWidth: isDynamic ? null : 2560,
            alignment: hasCustom ? Alignment.center : preset.wallpaperAlignment,
            fit: BoxFit.cover,
          );

    if (enableBreathing && !isDynamic) {
      bg = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.028,
        maxOffsetY: 3.0,
        child: bg,
      );
    }

    if (!useWideDynamicStage) {
      bg = AnimatedContainer(
        duration: desktopResizingNotifier.value
            ? Duration.zero
            : const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        transform: Matrix4.identity()
          ..translateByDouble(-parallax.dx * 9.0, -parallax.dy * 6.0, 0.0, 1.0)
          ..scaleByDouble(1.036, 1.036, 1.0, 1.0),
        transformAlignment: Alignment.center,
        child: bg,
      );
    }

    // 清透琉璃态或 0% 纯透明模式下彻底撤除雾面暗色遮罩，完整释放 16:9 横版大立绘与高清壁纸锐度
    final pureClear = dimOpacity <= 0.01;
    final overlayBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
    final alphaTop = pureClear
        ? 0.0
        : (crystalMode
            ? (dimOpacity * 0.42).clamp(0.0, 0.46)
            : (dimOpacity * (tokens.isDark ? 0.92 : 0.98)).clamp(0.0, 0.82));
    final alphaBottom = pureClear
        ? 0.0
        : (crystalMode
            ? (dimOpacity * 0.72).clamp(0.0, 0.58)
            : (dimOpacity * (tokens.isDark ? 1.08 : 1.12)).clamp(0.0, 0.88));

    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 520),
          color: tokens.scaffoldBg,
        ),
        RepaintBoundary(
          child: ClipRect(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 680),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: SizedBox.expand(
                key: ValueKey('chat_bg_${preset.name}_$source'),
                child: bg,
              ),
            ),
          ),
        ),
        DesktopCinemaAmbientAurora(
          primaryColor: tokens.accent,
          secondaryColor: tokens.secondaryAccent,
          isDark: tokens.isDark,
          effectLevel: effectLevel,
        ),
        if (!pureClear)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    overlayBase.withOpacityCompat(alphaTop),
                    overlayBase.withOpacityCompat(alphaBottom),
                  ],
                ),
              ),
            ),
          ),
        if ((ambientEffectOverride ?? preset.ambientEffect) !=
                ThemeAmbientEffectType.none &&
            effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: ambientEffectOverride ?? preset.ambientEffect,
            primaryColor: character.accentColor,
            secondaryColor: tokens.secondaryAccent,
            particleCount: 24,
            isDark: tokens.isDark,
            level: effectLevel,
          ),
      ],
    );
  }
}

/// 左翼：无消息遮挡的角色正常 9:16 竖版动态 / Live2D 专属立绘舞台（含鼠标追光视差 + AI 回应流光星环 + 双比例联动标）
class _DesktopPortraitTheaterWing extends StatefulWidget {
  const _DesktopPortraitTheaterWing({
    required this.character,
    required this.allCharacters,
    required this.latestStatus,
    required this.isGenerating,
    required this.enableBreathing,
    required this.cinemaFocusMode,
    required this.dualBackdropActive,
    required this.live2dController,
    required this.onBackHome,
    required this.onSwitchCharacter,
    required this.onImportPortrait,
    required this.onCustomBackground,
    required this.onOpenVoiceStudio,
    required this.voiceLabel,
    required this.autoSpeakEnabled,
    required this.isVoiceSpeaking,
    required this.activeVoiceEmotion,
    required this.onCollapseWing,
    this.showAffinity = true,
  });

  final CharacterCardModel character;
  final List<CharacterCardModel> allCharacters;
  final CharacterStatusData? latestStatus;
  final bool isGenerating;
  final bool enableBreathing;
  final bool cinemaFocusMode;
  final bool dualBackdropActive;
  final TavernLive2dController live2dController;
  final VoidCallback onBackHome;
  final ValueChanged<String> onSwitchCharacter;
  final VoidCallback onImportPortrait;
  final VoidCallback onCustomBackground;
  final VoidCallback onOpenVoiceStudio;
  final String voiceLabel;
  final bool autoSpeakEnabled;
  final bool isVoiceSpeaking;
  final String activeVoiceEmotion;
  final VoidCallback onCollapseWing;
  final bool showAffinity;

  @override
  State<_DesktopPortraitTheaterWing> createState() =>
      _DesktopPortraitTheaterWingState();
}

class _DesktopPortraitTheaterWingState
    extends State<_DesktopPortraitTheaterWing> {
  final ValueNotifier<Offset> _stageParallaxNotifier =
      ValueNotifier<Offset>(Offset.zero);

  @override
  void dispose() {
    _stageParallaxNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final character = widget.character;
    final allCharacters = widget.allCharacters;
    final latestStatus = widget.latestStatus;
    final isGenerating = widget.isGenerating;
    final enableBreathing = widget.enableBreathing;
    final live2dController = widget.live2dController;
    final onBackHome = widget.onBackHome;
    final onSwitchCharacter = widget.onSwitchCharacter;
    final onImportPortrait = widget.onImportPortrait;
    final onCustomBackground = widget.onCustomBackground;
    final onCollapseWing = widget.onCollapseWing;
    final tokens = context.tavernTokens;

    final activeType = character.effectivePortraitType;
    final isDynamic = activeType.isDynamic;
    final affinity = (latestStatus?.affinity ?? character.initialAffinity)
        .clamp(0, 100);
    final location = (latestStatus?.location.isNotEmpty ?? false)
        ? latestStatus!.location
        : character.initialLocation;
    final mood = latestStatus?.mood ?? '';

    Widget portrait = TavernPortraitImage(
      source: character.verticalPortraitSource ??
          TavernPortraitImage.seraphinaPortrait,
      portraitType: activeType,
      portraitMeta: character.verticalPortraitMeta,
      enableVideo: true,
      enableLive2d: true,
      interactive: character.verticalPortraitMeta.interactive,
      maxDecodeWidth: isDynamic ? null : 2048,
      live2dController: live2dController,
      alignment: const Alignment(0, -0.32),
      fallbackColors: character.themeColors,
    );

    if (enableBreathing && !isDynamic) {
      portrait = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.036,
        maxOffsetY: 3.5,
        child: portrait,
      );
    }

    return DesktopPrismaticRim(
      primaryColor: character.accentColor,
      secondaryColor: tokens.secondaryAccent,
      activeGlow: isGenerating || widget.cinemaFocusMode,
      borderRadius: BorderRadius.circular(24),
      child: LayoutBuilder(
        builder: (ctx, box) => MouseRegion(
          onHover: (e) {
            if (box.maxWidth <= 0 || box.maxHeight <= 0) return;
            final nx = ((e.localPosition.dx / box.maxWidth) - 0.5) * 2.0;
            final ny = ((e.localPosition.dy / box.maxHeight) - 0.5) * 2.0;
            _stageParallaxNotifier.value =
                Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0));
          },
          onExit: (_) => _stageParallaxNotifier.value = Offset.zero,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: character.accentColor.withOpacityCompat(
                  isGenerating ? 0.62 : 0.34,
                ),
                width: isGenerating ? 1.35 : 0.9,
              ),
              boxShadow: [
                BoxShadow(
                  color: character.accentColor.withOpacityCompat(
                    isGenerating ? 0.28 : 0.16,
                  ),
                  blurRadius: isGenerating ? 28 : 22,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. 全高无遮挡角色动态立绘 / Live2D（带轻柔 2.5D 鼠标追光视差，ValueNotifier 局部刷新零卡顿）
                RepaintBoundary(
                  child: ValueListenableBuilder<Offset>(
                    valueListenable: _stageParallaxNotifier,
                    builder: (context, parallax, child) => AnimatedContainer(
                      duration: desktopResizingNotifier.value
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      transform: Matrix4.identity()
                        ..translateByDouble(
                          -parallax.dx * 7.0,
                          -parallax.dy * 5.0,
                          0.0,
                          1.0,
                        )
                        ..scaleByDouble(1.032, 1.032, 1.0, 1.0),
                      transformAlignment: Alignment.center,
                      child: child,
                    ),
                    child: PortraitPokeOverlay(
                      characterName: character.name,
                      accentColor: character.accentColor,
                      bubbleTopOffset: 58.0,
                      child: portrait,
                    ),
                  ),
                ),

                // 1.5 影院舞台顶部跟随射灯柔光锥
                IgnorePointer(
                  child: ValueListenableBuilder<Offset>(
                    valueListenable: _stageParallaxNotifier,
                    builder: (context, parallax, _) => DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: Alignment(parallax.dx * 0.45, -0.92),
                          radius: 1.05,
                          colors: [
                            character.accentColor.withOpacityCompat(
                              widget.cinemaFocusMode ? 0.22 : 0.14,
                            ),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

          // 2. 顶部与底部柔光渐隐（中间绝不遮挡人物表情与立绘细节！）
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.16, 0.62, 1.0],
                  colors: [
                    Colors.black.withOpacityCompat(0.42),
                    Colors.transparent,
                    Colors.transparent,
                    Colors.black.withOpacityCompat(0.88),
                  ],
                ),
              ),
            ),
          ),

          // 3. 顶部快捷返回大厅 + 角色快切下拉 + 收起立绘台
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: Row(
              children: [
                GestureDetector(
                  onTap: onBackHome,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacityCompat(0.48),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withOpacityCompat(0.24),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 13,
                          color: Colors.white,
                        ),
                        SizedBox(width: 4),
                        Text(
                          '返回大厅',
                          style: TextStyle(
                            fontSize: 12.6,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                if (allCharacters.length > 1)
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: PopupMenuButton<String>(
                      tooltip: '切换同书架其他角色',
                      offset: const Offset(0, 38),
                      color: Color.alphaBlend(
                        character.accentColor
                            .withOpacityCompat(tokens.isDark ? 0.11 : 0.04),
                        tokens.surfaceElevated,
                      ).withOpacityCompat(tokens.isDark ? 0.94 : 0.97),
                      surfaceTintColor: Colors.transparent,
                      elevation: 16,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: character.accentColor.withOpacityCompat(
                            tokens.isDark ? 0.40 : 0.28,
                          ),
                        ),
                      ),
                      onSelected: onSwitchCharacter,
                      itemBuilder: (_) => allCharacters.map((c) {
                        final isCurrent = c.id == character.id;
                        final badge = c.dynamicBadgeLabel;
                        return PopupMenuItem<String>(
                          value: c.id,
                          child: Row(
                            children: [
                              TavernUserAvatar(
                                source: c.avatarMediaSource,
                                portraitType: c.effectivePortraitType,
                                portraitMeta: c.portraitMeta,
                                fallbackText: c.name,
                                accentColor: c.accentColor,
                                radius: 14,
                                enableDynamicMedia: true,
                                useDefaultUserAvatarFallback: false,
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Text(
                                  c.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: isCurrent
                                        ? FontWeight.w800
                                        : FontWeight.w500,
                                    color: isCurrent
                                        ? c.accentColor
                                        : tokens.primaryText,
                                  ),
                                ),
                              ),
                              if (badge != null) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5.5,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: c.accentColor.withOpacityCompat(0.16),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    badge,
                                    style: TextStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w700,
                                      color: c.accentColor,
                                    ),
                                  ),
                                ),
                              ],
                              if (isCurrent) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.check_rounded,
                                  size: 16,
                                  color: c.accentColor,
                                ),
                              ],
                            ],
                          ),
                        );
                      }).toList(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacityCompat(0.48),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withOpacityCompat(0.24),
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.swap_horiz_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                            SizedBox(width: 3),
                            Text(
                              '换角色',
                              style: TextStyle(
                                fontSize: 12.4,
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: '收起立绘舞台（宽屏纯享阅读）',
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withOpacityCompat(0.48),
                  ),
                  onPressed: onCollapseWing,
                  icon: const Icon(
                    Icons.chevron_left_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),

          // 4. 底部 Galgame 角色名牌 + 实时好感度/地点/心境浮岛 + 立绘快捷操作
          // 平板矮横屏 / 软键盘弹起时（box.maxHeight < 480）自动切换紧凑名牌，绝不与顶部按钮撞车溢出！
          Positioned(
            left: 14,
            right: 14,
            bottom: box.maxHeight < 360 ? 10 : 14,
            child: Builder(
              builder: (_) {
                final ultraShortWing = box.maxHeight < 280;
                final compactWing = box.maxHeight < 480;
                return ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.max(48.0, box.maxHeight - 62.0),
                  ),
                  child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!ultraShortWing)
                          Wrap(
                            spacing: 6,
                            runSpacing: 5,
                            children: [
                              if (character.dynamicBadgeLabel != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9.5,
                                    vertical: 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: character.accentColor
                                        .withOpacityCompat(0.90),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    character.dynamicBadgeLabel!,
                                    style: const TextStyle(
                                      fontSize: 11.6,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              if (widget.dualBackdropActive)
                                Container(
                                  key: const Key('desktop_dual_aspect_badge'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9.5,
                                    vertical: 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        tokens.accent.withOpacityCompat(0.88),
                                        tokens.secondaryAccent
                                            .withOpacityCompat(0.85),
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    '✦ 16:9 横版背景联动',
                                    style: TextStyle(
                                      fontSize: 11.6,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              if (isGenerating)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9.5,
                                    vertical: 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacityCompat(0.55),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: character.accentColor
                                          .withOpacityCompat(0.65),
                                    ),
                                  ),
                                  child: const Text(
                                    '✦ 正在回应中…',
                                    style: TextStyle(
                                      fontSize: 11.6,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        if (!ultraShortWing) const SizedBox(height: 6),
                        Text(
                          character.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compactWing ? 20 : 24,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                            letterSpacing: 0.4,
                            shadows: const [
                              Shadow(blurRadius: 12, color: Color(0xCC000000)),
                            ],
                          ),
                        ),
                        if (!ultraShortWing) ...[
                          const SizedBox(height: 2),
                          Text(
                            character.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: compactWing ? 12.6 : 13.6,
                              fontWeight: FontWeight.w500,
                              color: Color.lerp(
                                character.accentColor,
                                Colors.white,
                                0.52,
                              ),
                            ),
                          ),
                        ],
                        if (!ultraShortWing &&
                            (widget.showAffinity || !compactWing || location.isNotEmpty || mood.isNotEmpty)) ...[
                          SizedBox(height: compactWing ? 7 : 10),
                          // 实时状态胶囊（好感度可选显示 + 地点 + 心境；关闭好感度时仅保留纯净地点与心境）
                          Container(
                            padding: EdgeInsets.all(compactWing ? 8 : 11),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacityCompat(0.50),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: Colors.white.withOpacityCompat(0.18),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (widget.showAffinity)
                                  Row(
                                    key: const Key('portrait_wing_affinity_row'),
                                    children: [
                                      Icon(
                                        Icons.favorite_rounded,
                                        size: 15,
                                        color: character.accentColor,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        '羁绊好感 $affinity',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(999),
                                          child: Container(
                                            height: 6.5,
                                            color: Colors.white
                                                .withOpacityCompat(0.16),
                                            alignment: Alignment.centerLeft,
                                            child: FractionallySizedBox(
                                              widthFactor:
                                                  (affinity / 100.0).clamp(0.0, 1.0),
                                              child: Container(
                                                decoration: BoxDecoration(
                                                  gradient: LinearGradient(
                                                    colors: [
                                                      character.accentColor,
                                                      tokens.secondaryAccent,
                                                    ],
                                                  ),
                                                  boxShadow: [
                                                    BoxShadow(
                                                      color: character.accentColor
                                                          .withOpacityCompat(0.70),
                                                      blurRadius: 6,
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
                                if (!compactWing || !widget.showAffinity) ...[
                                  if (widget.showAffinity)
                                    const SizedBox(height: 7),
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(top: 1.5),
                                        child: Icon(
                                          Icons.location_on_outlined,
                                          size: 14,
                                          color: Colors.white
                                              .withOpacityCompat(0.82),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          mood.isNotEmpty
                                              ? '$location · $mood'
                                              : location,
                                          maxLines: compactWing ? 1 : 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.6,
                                            height: 1.38,
                                            color: Colors.white
                                                .withOpacityCompat(0.90),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                        if (!compactWing) ...[
                          const SizedBox(height: 9),
                          // 快捷立绘与背景切换按钮
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor:
                                        Colors.black.withOpacityCompat(0.42),
                                    side: BorderSide(
                                      color: Colors.white.withOpacityCompat(0.24),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 9.5,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                  ),
                                  onPressed: onImportPortrait,
                                  icon: Icon(
                                    Icons.auto_awesome_motion_rounded,
                                    size: 15.5,
                                    color: character.accentColor,
                                  ),
                                  label: const Text(
                                    '换动态立绘',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor:
                                        Colors.black.withOpacityCompat(0.42),
                                    side: BorderSide(
                                      color: Colors.white.withOpacityCompat(0.24),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 9.5,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                  ),
                                  onPressed: onCustomBackground,
                                  icon: Icon(
                                    Icons.wallpaper_rounded,
                                    size: 15.5,
                                    color: character.accentColor,
                                  ),
                                  label: const Text(
                                    '换剧场背景',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton(
                              key: const Key('desktop_wing_voice_studio_btn'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                backgroundColor: widget.isVoiceSpeaking
                                    ? character.accentColor
                                        .withOpacityCompat(0.28)
                                    : Colors.black.withOpacityCompat(0.46),
                                side: BorderSide(
                                  color: widget.isVoiceSpeaking ||
                                          widget.autoSpeakEnabled
                                      ? character.accentColor
                                          .withOpacityCompat(0.75)
                                      : Colors.white.withOpacityCompat(0.22),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 9.5,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(11),
                                ),
                              ),
                              onPressed: widget.onOpenVoiceStudio,
                              child: Row(
                                children: [
                                  Icon(
                                    widget.isVoiceSpeaking
                                        ? Icons.graphic_eq_rounded
                                        : Icons.record_voice_over_rounded,
                                    size: 15.5,
                                    color: character.accentColor,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      widget.isVoiceSpeaking
                                          ? '正在演绎 · ${widget.activeVoiceEmotion.isNotEmpty ? widget.activeVoiceEmotion : widget.voiceLabel}'
                                          : '配音声线 · ${widget.voiceLabel}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12.6,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7.5,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: widget.autoSpeakEnabled
                                          ? character.accentColor
                                              .withOpacityCompat(0.86)
                                          : Colors.white
                                              .withOpacityCompat(0.16),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      widget.autoSpeakEnabled ? '自动朗读' : '声线设置',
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
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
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

