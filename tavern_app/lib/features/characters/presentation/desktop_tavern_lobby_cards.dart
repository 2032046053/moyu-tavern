part of 'desktop_tavern_shell.dart';

/// 酒馆大厅顶部电影级迎宾英雄横幅
class _DesktopHeroBanner extends StatelessWidget {
  const _DesktopHeroBanner({
    required this.featured,
    required this.characterCount,
    required this.ownedBookCount,
    required this.walletBalance,
    required this.preset,
    required this.onResumeChat,
    required this.onImportCard,
    required this.onOpenThemeStore,
  });

  final CharacterCardModel featured;
  final int characterCount;
  final int ownedBookCount;
  final double walletBalance;
  final TavernThemePreset preset;
  final VoidCallback onResumeChat;
  final VoidCallback onImportCard;
  final VoidCallback onOpenThemeStore;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return DesktopPrismaticRim(
      primaryColor: tokens.accent,
      secondaryColor: featured.accentColor,
      activeGlow: true,
      borderRadius: BorderRadius.circular(24),
      child: Container(
      height: 144,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: tokens.accent.withOpacityCompat(0.42),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: tokens.accent.withOpacityCompat(tokens.isDark ? 0.18 : 0.12),
            blurRadius: 26,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          TavernPortraitImage(
            source: preset.wallpaperAssetFor(isWide: true),
            enableVideo: true,
            maxDecodeWidth: 2560,
            alignment: preset.wallpaperAlignment,
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: const [0.0, 0.56, 1.0],
                colors: [
                  const Color(0xFF0E1122).withOpacityCompat(0.90),
                  const Color(0xFF171832).withOpacityCompat(0.68),
                  featured.accentColor.withOpacityCompat(0.24),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8.5,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  tokens.accent,
                                  tokens.secondaryAccent,
                                ],
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '✦ 今夜推荐剧场',
                              style: TextStyle(
                                fontSize: 11.6,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '旅伴 $characterCount · 世界书 $ownedBookCount · 余额 ¥${walletBalance.toStringAsFixed(2)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.white.withOpacityCompat(0.84),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '与「${featured.name}」续写今夜的故事',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        featured.tagline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.8,
                          color: Colors.white.withOpacityCompat(0.84),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: featured.accentColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: onResumeChat,
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      label: const Text(
                        '推门进入剧场',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white70,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: onImportCard,
                          child: const Text(
                            '导入角色卡',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white70,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: onOpenThemeStore,
                          child: const Text(
                            '装扮换肤 →',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
    );
  }
}

/// 桌面端 3:4 精装二次元角色海报卡（悬停 3D 倾角 + 指针追光光晕 + 流光描边 + 一键星标置顶）
class _DesktopCharacterPosterCard extends StatefulWidget {
  const _DesktopCharacterPosterCard({
    required this.character,
    required this.focused,
    this.pinned = false,
    this.useStudioTiltFx = false,
    required this.onHover,
    required this.onTap,
    this.onOpenCompanion,
    this.onTogglePin,
    required this.onMoreTap,
  });

  final CharacterCardModel character;
  final bool focused;
  final bool pinned;
  final bool useStudioTiltFx;
  final VoidCallback onHover;
  final VoidCallback onTap;
  final VoidCallback? onOpenCompanion;
  final VoidCallback? onTogglePin;
  final VoidCallback onMoreTap;

  @override
  State<_DesktopCharacterPosterCard> createState() =>
      _DesktopCharacterPosterCardState();
}

class _DesktopCharacterPosterCardState
    extends State<_DesktopCharacterPosterCard> {
  bool _hovered = false;
  Timer? _videoDebounceTimer;
  bool _videoQuotaAcquired = false;

  void _setHovered(bool hovering) {
    _videoDebounceTimer?.cancel();
    if (!hovering) {
      if (_videoQuotaAcquired) {
        PortraitVideoQuota.instance.release();
        _videoQuotaAcquired = false;
      }
      if (_hovered && mounted) {
        setState(() => _hovered = false);
      }
      return;
    }

    widget.onHover();
    if (!_hovered && mounted) {
      setState(() => _hovered = true);
    }
    if (widget.character.effectivePortraitType != PortraitMediaType.video ||
        _videoQuotaAcquired) {
      return;
    }
    // 悬停防抖 260ms 后再申请全局唯一网格视频配额，防止快速掠过卡片频繁启停 libmpv / HTML5 视频解码器
    _videoDebounceTimer = Timer(const Duration(milliseconds: 260), () {
      if (!mounted || !_hovered || _videoQuotaAcquired) return;
      if (PortraitVideoQuota.instance.acquire()) {
        setState(() => _videoQuotaAcquired = true);
      }
    });
  }

  @override
  void dispose() {
    _videoDebounceTimer?.cancel();
    if (_videoQuotaAcquired) {
      PortraitVideoQuota.instance.release();
      _videoQuotaAcquired = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.character;
    final tokens = context.tavernTokens;
    final active = _hovered || widget.focused;

    final cardInner = Stack(
      fit: StackFit.expand,
      children: [
        // 高清立绘（桌面端与 Web 端网格静止展示高清首帧封面，悬停停顿 260ms 且获得全局配额后才激活单路 MP4 动态播放）
        AnimatedScale(
          scale: _hovered ? 1.055 : 1.0,
          duration: const Duration(milliseconds: 360),
          curve: Curves.easeOutCubic,
          child: TavernPortraitImage(
            source: c.verticalPortraitSource ??
                TavernPortraitImage.seraphinaPortrait,
            portraitType: c.effectivePortraitType,
            portraitMeta: c.verticalPortraitMeta,
            enableVideo: _videoQuotaAcquired,
            enableLive2d: false,
            maxDecodeWidth: 960,
            alignment: const Alignment(0, -0.45),
            fallbackColors: c.themeColors,
          ),
        ),

        // 电影级底部深色羽化遮罩（上半部完全清透展现角色面部与发丝）
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.44, 0.74, 1.0],
                colors: [
                  Colors.black.withOpacityCompat(0.16),
                  Colors.transparent,
                  Colors.black.withOpacityCompat(0.55),
                  Colors.black.withOpacityCompat(0.90),
                ],
              ),
            ),
          ),
        ),

        // 顶部左侧来源 + 动态角标（为右上角星标与更多按钮预留避让区）
        Positioned(
          top: 9,
          left: 9,
          right: widget.onTogglePin != null ? 72 : 40,
          child: Row(
            children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacityCompat(0.50),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withOpacityCompat(0.22),
                    ),
                  ),
                  child: Text(
                    c.isCustom ? '自建' : '世界书 ${c.lorebookCount}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.6,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
              if (c.dynamicBadgeLabel != null) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7.5,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: c.accentColor.withOpacityCompat(0.90),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    c.dynamicBadgeLabel!,
                    style: const TextStyle(
                      fontSize: 11.4,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),

        // 右上角贴边动作组：一键星标置顶（桌面端）+ 更多操作
        Positioned(
          top: 8,
          right: 8,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.onTogglePin != null) ...[
                Tooltip(
                  message: widget.pinned ? '取消星标置顶' : '星标置顶',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: Key('desktop_card_pin_${c.id}'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        widget.onTogglePin?.call();
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: widget.pinned
                              ? const Color(0xFFF59E0B)
                                  .withValues(alpha: 0.90)
                              : Colors.black
                                  .withOpacityCompat(_hovered ? 0.58 : 0.42),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: widget.pinned
                                ? const Color(0xFFFDE68A)
                                : Colors.white
                                    .withOpacityCompat(_hovered ? 0.36 : 0.22),
                          ),
                        ),
                        child: Icon(
                          widget.pinned
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 14.5,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 5),
              ],
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: Key('desktop_card_more_${c.id}'),
                  onTap: widget.onMoreTap,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: Colors.black
                          .withOpacityCompat(_hovered ? 0.58 : 0.42),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white
                            .withOpacityCompat(_hovered ? 0.36 : 0.22),
                      ),
                    ),
                    child: const Icon(
                      Icons.more_horiz_rounded,
                      size: 15,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),

        // 底部精致角色信息与悬停高亮入口
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                c.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16.8,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                  color: Colors.white,
                  shadows: [
                    Shadow(blurRadius: 8, color: Color(0xCC000000)),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                c.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.6,
                  fontWeight: FontWeight.w600,
                  color: Color.lerp(c.accentColor, Colors.white, 0.42),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                c.tagline,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.6,
                  height: 1.4,
                  color: Colors.white.withOpacityCompat(0.88),
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                child: _hovered
                    ? Padding(
                        padding: const EdgeInsets.only(top: 9),
                        child: Container(
                          height: 32,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                c.accentColor,
                                Color.lerp(
                                  c.accentColor,
                                  Colors.white,
                                  0.22,
                                )!,
                              ],
                            ),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          alignment: Alignment.center,
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '推门对话',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(width: 4),
                              Icon(
                                Icons.arrow_forward_rounded,
                                size: 14,
                                color: Colors.white,
                              ),
                            ],
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ],
    );

    Future<void> showCardContextMenu(Offset globalPos) async {
      final overlay =
          Overlay.of(context).context.findRenderObject() as RenderBox?;
      if (overlay == null) return;
      final menuTokens = context.tavernTokens;

      PopupMenuItem<String> buildCardItem({
        required String value,
        required IconData icon,
        required String label,
        Color? tint,
      }) {
        final tone = tint ?? c.accentColor;
        return PopupMenuItem<String>(
          value: value,
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: tone.withOpacityCompat(
                    menuTokens.isDark ? 0.16 : 0.11,
                  ),
                  borderRadius: BorderRadius.circular(7),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 15, color: tone),
              ),
              const SizedBox(width: 9),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: FontWeight.w500,
                  color: menuTokens.primaryText,
                ),
              ),
            ],
          ),
        );
      }

      final selected = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        color: Color.alphaBlend(
          c.accentColor.withOpacityCompat(menuTokens.isDark ? 0.11 : 0.04),
          menuTokens.surfaceElevated,
        ).withOpacityCompat(menuTokens.isDark ? 0.94 : 0.97),
        surfaceTintColor: Colors.transparent,
        elevation: 16,
        shadowColor: Colors.black.withOpacityCompat(
          menuTokens.isDark ? 0.52 : 0.14,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: c.accentColor.withOpacityCompat(
              menuTokens.isDark ? 0.38 : 0.26,
            ),
          ),
        ),
        items: [
          buildCardItem(
            value: 'chat',
            icon: Icons.chat_bubble_outline_rounded,
            label: '进入酒馆剧场对话',
          ),
          buildCardItem(
            value: 'new_chat',
            icon: Icons.add_comment_outlined,
            label: '同一张卡开启新聊天',
            tint: const Color(0xFF10B981),
          ),
          if (widget.onOpenCompanion != null)
            buildCardItem(
              value: 'companion',
              icon: Icons.favorite_border_rounded,
              label: '日常伴侣私聊（记忆互通）',
              tint: const Color(0xFFFB7299),
            ),
          if (widget.onTogglePin != null)
            buildCardItem(
              value: 'pin',
              icon: widget.pinned
                  ? Icons.star_border_rounded
                  : Icons.star_rounded,
              label: widget.pinned ? '取消大厅置顶' : '星标置顶到大厅前排',
              tint: const Color(0xFFF59E0B),
            ),
          if (c.isCustom)
            buildCardItem(
              value: 'edit',
              icon: Icons.edit_outlined,
              label: '编辑角色设定',
              tint: const Color(0xFF38BDF8),
            ),
          buildCardItem(
            value: 'export_png',
            icon: Icons.download_for_offline_outlined,
            label: '导出标准 PNG 角色卡',
            tint: const Color(0xFF10B981),
          ),
          buildCardItem(
            value: 'copy_open',
            icon: Icons.content_copy_rounded,
            label: '复制开场白',
          ),
          const PopupMenuDivider(height: 8),
          buildCardItem(
            value: 'more',
            icon: Icons.more_horiz_rounded,
            label: '更多操作 / 管理',
            tint: menuTokens.secondaryText,
          ),
        ],
      );
      if (!context.mounted || selected == null) return;
      switch (selected) {
        case 'chat':
          widget.onTap();
          break;
        case 'new_chat':
          context.push('/chat/${Uri.encodeComponent(c.id)}?newChat=1');
          break;
        case 'companion':
          widget.onOpenCompanion?.call();
          break;
        case 'pin':
          widget.onTogglePin?.call();
          break;
        case 'edit':
          context.push('/create-tavern?edit=${Uri.encodeComponent(c.id)}');
          break;
        case 'export_png':
          try {
            final saved =
                await CharacterCardPngExporter.exportCharacterCardPng(c);
            if (!context.mounted) return;
            if (saved != null) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已导出标准 PNG 角色卡：$saved')),
              );
            }
          } catch (e) {
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('导出角色卡失败：$e')),
            );
          }
          break;
        case 'copy_open':
          await Clipboard.setData(ClipboardData(text: c.openingMessage));
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已复制「${c.name}」的开场白')),
          );
          break;
        case 'more':
          widget.onMoreTap();
          break;
      }
    }

    if (widget.useStudioTiltFx) {
      return RepaintBoundary(
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: (d) => showCardContextMenu(d.globalPosition),
          child: DesktopTiltSpotlightCard(
            borderRadius: 22,
            accentColor: c.accentColor,
            secondaryColor: tokens.secondaryAccent,
            surfaceColor: const Color(0xFF0E1220),
            borderColor: c.accentColor.withValues(alpha: 0.35),
            isDark: true,
            focused: widget.focused || widget.pinned,
            onTap: widget.onTap,
            onHoverChanged: _setHovered,
            child: cardInner,
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: DesktopHoloTiltCard(
        accentColor: c.accentColor,
        secondaryColor: Color.lerp(c.accentColor, Colors.white, 0.42),
        borderRadius: BorderRadius.circular(22),
        maxTiltDeg: 4.8,
        hoverElevationY: -6.0,
        onHoverChanged: _setHovered,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: widget.onTap,
            onSecondaryTapUp: (d) => showCardContextMenu(d.globalPosition),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: active
                      ? c.accentColor
                      : c.accentColor.withOpacityCompat(0.35),
                  width: active ? 1.85 : 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (active ? c.accentColor : Colors.black)
                        .withOpacityCompat(active ? 0.36 : 0.22),
                    blurRadius: active ? 28 : 16,
                    offset: Offset(0, active ? 12 : 8),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: cardInner,
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面端右侧常驻悬浮「角色立绘聚光档案舞台」（棱镜流光外框 + 悬停 2.5D 立绘追光 + 星标与一键收起）
class _DesktopCharacterSpotlightPanel extends StatefulWidget {
  const _DesktopCharacterSpotlightPanel({
    required this.character,
    required this.enableBreathing,
    this.enableVideo = true,
    required this.blur,
    this.isPinned = false,
    this.onTogglePin,
    this.onClosePanel,
    required this.onEnterChat,
    this.onEnterCompanion,
    required this.onMoreActions,
  });

  final CharacterCardModel character;
  final bool enableBreathing;
  final bool enableVideo;
  final double blur;
  final bool isPinned;
  final VoidCallback? onTogglePin;
  final VoidCallback? onClosePanel;
  final VoidCallback onEnterChat;
  final VoidCallback? onEnterCompanion;
  final VoidCallback onMoreActions;

  @override
  State<_DesktopCharacterSpotlightPanel> createState() =>
      _DesktopCharacterSpotlightPanelState();
}

class _DesktopCharacterSpotlightPanelState
    extends State<_DesktopCharacterSpotlightPanel> {
  final ValueNotifier<Offset> _portraitParallaxNotifier =
      ValueNotifier<Offset>(Offset.zero);

  @override
  void dispose() {
    _portraitParallaxNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final character = widget.character;
    final enableBreathing = widget.enableBreathing;
    final blur = widget.blur;
    final onEnterChat = widget.onEnterChat;
    final onMoreActions = widget.onMoreActions;
    final tokens = context.tavernTokens;
    final isDynamic = character.effectivePortraitType.isDynamic;
    final panelRadius = BorderRadius.circular(isWindowsDesktopApp ? 18 : 24);
    final panelGlass = GlassSurface(
      key: isWindowsDesktopApp ? ValueKey('spotlight_${character.id}') : null,
      blur: isWindowsDesktopApp ? 8.0 : (blur + 6).clamp(14.0, 24.0),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark
            ? (isWindowsDesktopApp ? 0.76 : 0.80)
            : (isWindowsDesktopApp ? 0.82 : 0.88),
      ),
      borderColor: isWindowsDesktopApp
          ? (tokens.isDark
              ? Colors.white.withOpacityCompat(0.11)
              : Colors.white.withOpacityCompat(0.76))
          : character.accentColor.withOpacityCompat(0.42),
      borderRadius: panelRadius,
      boxShadow: [
        BoxShadow(
          color: (isWindowsDesktopApp ? Colors.black : character.accentColor)
              .withOpacityCompat(isWindowsDesktopApp ? 0.14 : 0.22),
          blurRadius: isWindowsDesktopApp ? 22 : 30,
          offset: Offset(0, isWindowsDesktopApp ? 8 : 12),
        ),
      ],
      child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 上半部 58%：无遮挡全高清角色动态/微呼吸立绘展示窗（支持鼠标 2.5D 追光视差）
              Expanded(
                flex: 6,
                child: LayoutBuilder(
                  builder: (ctx, box) => MouseRegion(
                    onHover: (e) {
                      if (box.maxWidth <= 0 || box.maxHeight <= 0) return;
                      final nx =
                          ((e.localPosition.dx / box.maxWidth) - 0.5) * 2.0;
                      final ny =
                          ((e.localPosition.dy / box.maxHeight) - 0.5) * 2.0;
                      _portraitParallaxNotifier.value =
                          Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0));
                    },
                    onExit: (_) =>
                        _portraitParallaxNotifier.value = Offset.zero,
                    child: ClipRect(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ValueListenableBuilder<Offset>(
                            valueListenable: _portraitParallaxNotifier,
                            builder: (context, parallax, child) =>
                                AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              transform: Matrix4.identity()
                                ..translateByDouble(
                                  -parallax.dx * 8.0,
                                  -parallax.dy * 6.0,
                                  0.0,
                                  1.0,
                                )
                                ..scaleByDouble(1.04, 1.04, 1.0, 1.0),
                              transformAlignment: Alignment.center,
                              child: child,
                            ),
                            child: LivingPortraitMotion(
                              enabled: enableBreathing && !isDynamic,
                              maxScale: 1.036,
                              maxOffsetY: 3.0,
                              child: TavernPortraitImage(
                                source: character.verticalPortraitSource ??
                                    TavernPortraitImage.seraphinaPortrait,
                                portraitType: character.effectivePortraitType,
                                portraitMeta: character.verticalPortraitMeta,
                                enableVideo: widget.enableVideo,
                                enableLive2d: false,
                                maxDecodeWidth: 1200,
                                alignment: const Alignment(0, -0.38),
                                fallbackColors: character.themeColors,
                              ),
                            ),
                          ),
                          // 顶部电影聚光柔光锥
                          IgnorePointer(
                            child: ValueListenableBuilder<Offset>(
                              valueListenable: _portraitParallaxNotifier,
                              builder: (context, parallax, _) => DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: RadialGradient(
                                    center: Alignment(
                                      parallax.dx * 0.4,
                                      -0.9,
                                    ),
                                    radius: 1.05,
                                    colors: [
                                      character.accentColor
                                          .withOpacityCompat(0.18),
                                      Colors.transparent,
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  stops: const [0.0, 0.65, 1.0],
                                  colors: [
                                    Colors.black.withOpacityCompat(0.10),
                                    Colors.transparent,
                                    tokens.surfaceElevated,
                                  ],
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: DesktopAuroraBorderLine(
                              primaryColor: character.accentColor,
                              secondaryColor: tokens.secondaryAccent,
                              height: 1.6,
                              animate: false,
                              opacity: 0.85,
                            ),
                          ),
                          Positioned(
                            top: 12,
                            left: 12,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacityCompat(0.52),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: character.accentColor
                                      .withOpacityCompat(0.65),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 12,
                                    color: character.accentColor,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    character.dynamicBadgeLabel ?? '高清立绘聚光',
                                    style: const TextStyle(
                                      fontSize: 11.8,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (widget.onTogglePin != null ||
                              widget.onClosePanel != null)
                            Positioned(
                              top: 10,
                              right: 10,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (widget.onTogglePin != null)
                                    Tooltip(
                                      message:
                                          widget.isPinned ? '取消星标置顶' : '星标置顶',
                                      child: GestureDetector(
                                        onTap: () {
                                          HapticFeedback.selectionClick();
                                          widget.onTogglePin?.call();
                                        },
                                        child: Container(
                                          width: 28,
                                          height: 28,
                                          decoration: BoxDecoration(
                                            color: widget.isPinned
                                                ? const Color(0xFFF59E0B)
                                                    .withValues(alpha: 0.9)
                                                : Colors.black
                                                    .withValues(alpha: 0.52),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: widget.isPinned
                                                  ? const Color(0xFFFDE68A)
                                                  : Colors.white
                                                      .withValues(alpha: 0.25),
                                            ),
                                          ),
                                          child: Icon(
                                            widget.isPinned
                                                ? Icons.star_rounded
                                                : Icons.star_border_rounded,
                                            size: 15,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (widget.onClosePanel != null) ...[
                                    const SizedBox(width: 6),
                                    Tooltip(
                                      message: '收起右侧角色档案台',
                                      child: GestureDetector(
                                        onTap: () {
                                          HapticFeedback.selectionClick();
                                          widget.onClosePanel?.call();
                                        },
                                        child: Container(
                                          width: 28,
                                          height: 28,
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withValues(alpha: 0.52),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: Colors.white
                                                  .withValues(alpha: 0.25),
                                            ),
                                          ),
                                          child: const Icon(
                                            Icons.chevron_right_rounded,
                                            size: 17,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // 下半部 42%：角色档案、开场白摘录与流光进入按钮
            Expanded(
              flex: 5,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                character.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w900,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Text(
                                character.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w600,
                                  color: character.accentColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '角色管理（立绘 / 编辑 / 导出）',
                          onPressed: onMoreActions,
                          icon: Icon(
                            Icons.more_vert_rounded,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: character.tags.take(4).map((t) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: character.accentColor
                                .withOpacityCompat(tokens.isDark ? 0.18 : 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            t,
                            style: TextStyle(
                              fontSize: 12.0,
                              fontWeight: FontWeight.w700,
                              color: character.accentColor,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: tokens.surfaceGlass,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: SingleChildScrollView(
                          physics: const BouncingScrollPhysics(),
                          child: Text(
                            character.openingMessage.isNotEmpty
                                ? character.openingMessage
                                : character.tagline,
                            style: TextStyle(
                              fontSize: 12.2,
                              height: 1.55,
                              color: tokens.narrationText,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 44,
                      child: Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: character.accentColor,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: onEnterChat,
                              icon: const Icon(Icons.forum_rounded, size: 17),
                              label: Text(
                                '推门与「${character.name}」对话',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.0,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.15,
                                ),
                              ),
                            ),
                          ),
                          if (widget.onEnterCompanion != null) ...[
                            const SizedBox(width: 8),
                            Tooltip(
                              message: '以好友身份日常私聊（自动共享酒馆记忆）',
                              child: OutlinedButton(
                                key: const Key('spotlight_companion_chat_btn'),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(44, 44),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                  ),
                                  side: BorderSide(
                                    color: const Color(0xFFFB7299)
                                        .withOpacityCompat(0.55),
                                  ),
                                  backgroundColor: const Color(0xFFFB7299)
                                      .withOpacityCompat(
                                    tokens.isDark ? 0.16 : 0.08,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                                onPressed: widget.onEnterCompanion,
                                child: const Icon(
                                  Icons.favorite_rounded,
                                  size: 18,
                                  color: Color(0xFFFB7299),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 360),
      switchInCurve: Curves.easeOutCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: isWindowsDesktopApp
          ? panelGlass
          : DesktopPrismaticRim(
              key: ValueKey('spotlight_${character.id}'),
              primaryColor: character.accentColor,
              secondaryColor: tokens.secondaryAccent,
              activeGlow: true,
              borderRadius: panelRadius,
              child: panelGlass,
            ),
    );
  }
}
