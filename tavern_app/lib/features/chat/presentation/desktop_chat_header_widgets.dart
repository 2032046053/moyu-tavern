part of 'desktop_chat_stage.dart';

/// 桌面端中枢对话剧场顶栏
class _DesktopChatHeaderBar extends StatelessWidget {
  const _DesktopChatHeaderBar({
    required this.character,
    required this.session,
    required this.prefs,
    required this.showPortraitWing,
    required this.showInspector,
    required this.cinemaFocusMode,
    required this.crystalBackdropMode,
    this.isPinned = false,
    this.onTogglePin,
    this.showRecentCompanionsStrip = false,
    this.onToggleRecentCompanionsStrip,
    required this.onBackHome,
    required this.onTogglePortraitWing,
    required this.onToggleCrystalMode,
    required this.onToggleCinemaFocus,
    required this.onTogglePureShowcase,
    required this.onOpenThemeWorkshop,
    required this.onSwitchModel,
    required this.onToggleReadingMode,
    required this.onToggleInspector,
    this.bookmarkCount = 0,
    required this.onSearchChat,
    required this.onOpenBookmarks,
    required this.onOpenCheckpoints,
    required this.onExportNovel,
    required this.onExportPngCard,
    this.onOpenContextCompiler,
    this.onOpenStoryState,
    this.onOpenWorldlineTree,
    this.onOpenGroupTheater,
    this.onOpenCompanionChat,
    this.onOpenChronicle,
    this.onOpenGiftDrawer,
    this.onOpenPhonePeek,
    this.onOpenImpersonate,
    this.onStartNewChat,
    this.onOpenCardStatusHud,
    this.onOpenMemoryVault,
    this.onOpenRegexWorkshop,
    this.onImportJsonl,
    this.compactChrome = false,
  });

  final CharacterCardModel character;
  final ChatSessionState session;
  final UiPreferences prefs;
  final bool showPortraitWing;
  final bool showInspector;
  final bool cinemaFocusMode;
  final bool crystalBackdropMode;
  final bool isPinned;
  final VoidCallback? onTogglePin;
  final bool showRecentCompanionsStrip;
  final VoidCallback? onToggleRecentCompanionsStrip;
  final VoidCallback onBackHome;
  final VoidCallback onTogglePortraitWing;
  final VoidCallback onToggleCrystalMode;
  final VoidCallback onToggleCinemaFocus;
  final VoidCallback onTogglePureShowcase;
  final VoidCallback onOpenThemeWorkshop;
  final VoidCallback onSwitchModel;
  final VoidCallback onToggleReadingMode;
  final VoidCallback onToggleInspector;
  final int bookmarkCount;
  final VoidCallback onSearchChat;
  final VoidCallback onOpenBookmarks;
  final VoidCallback onOpenCheckpoints;
  final VoidCallback onExportNovel;
  final VoidCallback onExportPngCard;
  final VoidCallback? onOpenContextCompiler;
  final VoidCallback? onOpenStoryState;
  final VoidCallback? onOpenWorldlineTree;
  final VoidCallback? onOpenGroupTheater;
  final VoidCallback? onOpenCompanionChat;
  final VoidCallback? onOpenChronicle;
  final VoidCallback? onOpenGiftDrawer;
  final VoidCallback? onOpenPhonePeek;
  final VoidCallback? onOpenImpersonate;
  final VoidCallback? onStartNewChat;
  final VoidCallback? onOpenCardStatusHud;
  final VoidCallback? onOpenMemoryVault;
  final VoidCallback? onOpenRegexWorkshop;
  final VoidCallback? onImportJsonl;
  final bool compactChrome;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final metrics = TavernAdaptiveMetrics.of(context);
    final isTouchPrimary = metrics.isTouchPrimary;
    final isTouchTablet = metrics.isTouchTablet;
    final btnExtent = metrics.headerButtonExtent;
    final pillHeight = isTouchTablet ? 36.0 : 32.0;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: compactChrome ? 6 : 10,
      ),
      child: LayoutBuilder(
        builder: (context, headerBox) {
          final barW = headerBox.maxWidth;
          final compactPills = barW < (isTouchTablet ? 760 : 760);
          final ultraCompact = barW < (isTouchTablet ? 560 : 540);
          final showHeaderNewChatBtn =
              onStartNewChat != null && barW >= (isTouchTablet ? 640 : 580);
          final modelMaxW =
              ultraCompact ? 94.0 : (compactPills ? 116.0 : 162.0);
          final readableHeaderAccent = readableRightDockAccent(
            character.accentColor,
            tokens.isDark,
          );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (!showPortraitWing) ...[
                IconButton(
                  tooltip: '返回酒馆大厅',
                  visualDensity: VisualDensity.compact,
                  constraints: BoxConstraints.tightFor(
                    width: btnExtent,
                    height: btnExtent,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: onBackHome,
                  icon: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: isTouchTablet ? 18 : 16,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Semantics(
                button: true,
                label: showPortraitWing ? '收起左侧立绘舞台' : '展开左侧立绘舞台',
                child: Tooltip(
                  message: showPortraitWing ? '收起左侧立绘舞台' : '展开左侧立绘舞台',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: onTogglePortraitWing,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: btnExtent,
                        height: btnExtent,
                        decoration: BoxDecoration(
                          color: showPortraitWing
                              ? character.accentColor.withOpacityCompat(
                                  tokens.isDark ? 0.18 : 0.12,
                                )
                              : tokens.surfaceGlass.withOpacityCompat(0.55),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: showPortraitWing
                                ? character.accentColor.withOpacityCompat(0.42)
                                : tokens.glassBorder,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: CustomPaint(
                          size: Size(isTouchTablet ? 17 : 15, isTouchTablet ? 17 : 15),
                          painter: _HeaderVectorIconPainter(
                            kind: _HeaderGlyphKind.sidebar,
                            color: showPortraitWing
                                ? character.accentColor
                                : tokens.primaryText,
                            filled: showPortraitWing,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (onTogglePin != null) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: isPinned ? '取消星标置顶' : '星标置顶到桌面大厅',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const Key('desktop_chat_pin_btn'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onTogglePin?.call();
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: btnExtent,
                        height: btnExtent,
                        decoration: BoxDecoration(
                          color: isPinned
                              ? const Color(0xFFF59E0B).withValues(alpha: 0.22)
                              : tokens.surfaceGlass.withOpacityCompat(0.55),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: isPinned
                                ? const Color(0xFFF59E0B)
                                    .withValues(alpha: 0.72)
                                : tokens.glassBorder,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          isPinned
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: isTouchTablet ? 18 : 16,
                          color: isPinned
                              ? const Color(0xFFF59E0B)
                              : tokens.secondaryText,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              if (onToggleRecentCompanionsStrip != null) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: showRecentCompanionsStrip
                      ? '隐藏最近活跃旅伴速切条'
                      : '展开最近活跃旅伴速切条（常驻）',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const Key('desktop_recent_companions_toggle_btn'),
                      onTap: onToggleRecentCompanionsStrip,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: btnExtent,
                        height: btnExtent,
                        decoration: BoxDecoration(
                          color: showRecentCompanionsStrip
                              ? character.accentColor.withOpacityCompat(
                                  tokens.isDark ? 0.22 : 0.14,
                                )
                              : tokens.surfaceGlass.withOpacityCompat(0.55),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: showRecentCompanionsStrip
                                ? character.accentColor.withOpacityCompat(0.62)
                                : tokens.glassBorder,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          showRecentCompanionsStrip
                              ? Icons.groups_rounded
                              : Icons.groups_outlined,
                          size: isTouchTablet ? 18 : 16.5,
                          color: showRecentCompanionsStrip
                              ? character.accentColor
                              : tokens.secondaryText,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      character.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compactPills ? 16.0 : 17.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                        color: tokens.primaryText,
                        height: 1.22,
                      ),
                    ),
                    if (!compactChrome) ...[
                      const SizedBox(height: 1.5),
                      Text(
                        session.isGenerating
                            ? '正在为你编织下一段剧情…'
                            : ((compactPills || isTouchPrimary)
                                ? character.title
                                : '${character.title} · Enter 发送 / Shift+Enter 换行'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.6,
                          height: 1.28,
                          color: session.isGenerating
                              ? character.accentColor
                              : tokens.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              // 模型切换胶囊（与右侧 4 枚微光胶囊严格等高齐平，平板横屏自动限宽与放大触控高度）
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: onSwitchModel,
                  child: Container(
                    height: pillHeight,
                    constraints: BoxConstraints(maxWidth: modelMaxW),
                    padding: EdgeInsets.symmetric(
                      horizontal: ultraCompact ? 8 : 11,
                    ),
                    decoration: BoxDecoration(
                      color: character.accentColor.withOpacityCompat(0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: character.accentColor.withOpacityCompat(0.38),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: ValueListenableBuilder<LocalSubscriptionState>(
                      valueListenable: localSubscriptionManager.stateNotifier,
                      builder: (context, subState, _) {
                        final label = subState.isActive
                            ? subState.activeModelId
                            : (session.lastBilling.isEmpty
                                ? session.activeModelName
                                : session.lastBilling.split('\n').first);
                        final leadIcon = subState.isGemini
                            ? Icons.auto_awesome_rounded
                            : (subState.isChatGpt
                                ? Icons.computer_rounded
                                : Icons.bolt_rounded);
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Icon(
                              leadIcon,
                              size: 14.5,
                              color: character.accentColor,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.4,
                                  height: 1.24,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            const SizedBox(width: 1),
                            Icon(
                              Icons.arrow_drop_down_rounded,
                              size: 16,
                              color: tokens.secondaryText,
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              _HeaderActionPill(
                key: const Key('desktop_crystal_mode_btn'),
                tooltip: crystalBackdropMode
                    ? '当前：水晶清透模式（透出背后 16:9 横版大立绘，Alt+T 切护眼）'
                    : '当前：专注护眼模式（点击 Alt+T 切水晶清透透视背景）',
                glyph: _HeaderGlyphKind.crystal,
                label: crystalBackdropMode ? '清透' : '护眼',
                compactIconOnly: compactPills,
                active: crystalBackdropMode,
                accentColor: character.accentColor,
                onTap: onToggleCrystalMode,
              ),
              const SizedBox(width: 4),
              _HeaderActionPill(
                key: const Key('desktop_cinema_focus_btn'),
                tooltip: cinemaFocusMode
                    ? '退出影院巨幕聚焦（Alt+F）'
                    : '影院巨幕聚焦模式：扩宽立绘大舞台（Alt+F）',
                glyph: _HeaderGlyphKind.cinema,
                label: '巨幕',
                compactIconOnly: compactPills,
                active: cinemaFocusMode,
                accentColor: character.accentColor,
                onTap: onToggleCinemaFocus,
              ),
              const SizedBox(width: 4),
              _HeaderActionPill(
                key: const Key('desktop_pure_portrait_btn'),
                tooltip: '纯享立绘 / 16:9 横版大背景欣赏模式（Alt+H）',
                glyph: _HeaderGlyphKind.showcase,
                label: '纯享',
                compactIconOnly: compactPills,
                active: false,
                accentColor: character.accentColor,
                onTap: onTogglePureShowcase,
              ),
              const SizedBox(width: 4),
              _HeaderActionPill(
                key: const Key('desktop_chat_theme_workshop_btn'),
                tooltip: '高定风格工坊：星穹光波极速换肤（Alt+P）',
                glyph: _HeaderGlyphKind.palette,
                label: '风格',
                compactIconOnly: compactPills,
                active: false,
                accentColor: tokens.accent,
                onTap: onOpenThemeWorkshop,
              ),
              const SizedBox(width: 4),
              if (showHeaderNewChatBtn) ...[
                Tooltip(
                  message: '同一张卡开启新聊天（自动归档原对话，随时可切回）',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const Key('desktop_header_new_chat_btn'),
                      onTap: session.isGenerating ? null : onStartNewChat,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: btnExtent,
                        height: btnExtent,
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981).withOpacityCompat(
                            tokens.isDark ? 0.18 : 0.12,
                          ),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: const Color(0xFF10B981)
                                .withOpacityCompat(0.45),
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.add_comment_outlined,
                          size: isTouchTablet ? 17 : 15.5,
                          color: session.isGenerating
                              ? tokens.secondaryText.withOpacityCompat(0.45)
                              : const Color(0xFF10B981),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              PopupMenuButton<String>(
                key: const Key('desktop_rp_tools_menu_btn'),
                tooltip: '深度 RP 工具箱（搜索 / 金句书签 / 剧情存档 / 导出电子书）',
                padding: EdgeInsets.zero,
                offset: const Offset(0, 38),
                color: Color.alphaBlend(
                  character.accentColor
                      .withOpacityCompat(tokens.isDark ? 0.12 : 0.05),
                  tokens.surfaceElevated,
                ).withOpacityCompat(tokens.isDark ? 0.93 : 0.97),
                surfaceTintColor: Colors.transparent,
                elevation: 16,
                shadowColor:
                    Colors.black.withOpacityCompat(tokens.isDark ? 0.55 : 0.15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: character.accentColor.withOpacityCompat(
                      tokens.isDark ? 0.42 : 0.30,
                    ),
                    width: 1.0,
                  ),
                ),
                onSelected: (v) {
                  switch (v) {
                    case 'new_chat':
                      onStartNewChat?.call();
                      break;
                    case 'companion_chat':
                      onOpenCompanionChat?.call();
                      break;
                    case 'context_compiler':
                      onOpenContextCompiler?.call();
                      break;
                    case 'story_state':
                      onOpenStoryState?.call();
                      break;
                    case 'worldline_tree':
                      onOpenWorldlineTree?.call();
                      break;
                    case 'group_theater':
                      onOpenGroupTheater?.call();
                      break;
                    case 'search':
                      onSearchChat();
                      break;
                    case 'bookmarks':
                      onOpenBookmarks();
                      break;
                    case 'checkpoints':
                      onOpenCheckpoints();
                      break;
                    case 'phone_peek':
                      onOpenPhonePeek?.call();
                      break;
                    case 'impersonate':
                      onOpenImpersonate?.call();
                      break;
                    case 'chronicle':
                      onOpenChronicle?.call();
                      break;
                    case 'gift_drawer':
                      onOpenGiftDrawer?.call();
                      break;
                    case 'card_status_hud':
                      onOpenCardStatusHud?.call();
                      break;
                    case 'memory_vault':
                      onOpenMemoryVault?.call();
                      break;
                    case 'regex_workshop':
                      onOpenRegexWorkshop?.call();
                      break;
                    case 'import_jsonl':
                      onImportJsonl?.call();
                      break;
                    case 'export_novel':
                      onExportNovel();
                      break;
                    case 'export_png':
                      onExportPngCard();
                      break;
                  }
                },
                itemBuilder: (_) {
                  PopupMenuItem<String> buildToolItem({
                    required String value,
                    required IconData icon,
                    required String label,
                    String? badge,
                    Color? tint,
                  }) {
                    final tone = tint ?? character.accentColor;
                    return PopupMenuItem<String>(
                      value: value,
                      height: 42,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              color: tone.withOpacityCompat(
                                tokens.isDark ? 0.18 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: tone.withOpacityCompat(0.32),
                                width: 0.75,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Icon(icon, size: 15, color: tone),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 13.2,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          if (badge != null && badge.isNotEmpty) ...[
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: tone.withOpacityCompat(
                                  tokens.isDark ? 0.16 : 0.10,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                badge,
                                style: TextStyle(
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w700,
                                  color: tone,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }

                  return <PopupMenuEntry<String>>[
                    if (onStartNewChat != null)
                      buildToolItem(
                        value: 'new_chat',
                        icon: Icons.add_comment_outlined,
                        label: '开启新聊天（归档当前对话重开）',
                        badge: '新开',
                        tint: const Color(0xFF10B981),
                      ),
                    if (onOpenCompanionChat != null)
                      buildToolItem(
                        value: 'companion_chat',
                        icon: Icons.favorite_rounded,
                        label: '切换日常好友私聊（记忆互通）',
                        badge: '日常',
                        tint: const Color(0xFFFB7299),
                      ),
                    if (onOpenGroupTheater != null)
                      buildToolItem(
                        value: 'group_theater',
                        icon: Icons.theater_comedy_rounded,
                        label: '多角色群聊剧场与导演席位',
                        badge: session.groupConfig.isGroupActive
                            ? '${session.groupConfig.members.length}人'
                            : '群聊',
                        tint: const Color(0xFFEC4899),
                      ),
                    if (onOpenWorldlineTree != null)
                      buildToolItem(
                        value: 'worldline_tree',
                        icon: Icons.account_tree_rounded,
                        label: '世界线分支树与并排对比',
                        badge: 'Diff',
                        tint: const Color(0xFF8B5CF6),
                      ),
                    if (onOpenContextCompiler != null)
                      buildToolItem(
                        value: 'context_compiler',
                        icon: Icons.tune_rounded,
                        label: '上下文编译器与 Token 预算',
                        badge: 'AST',
                        tint: const Color(0xFF06B6D4),
                      ),
                    if (onOpenStoryState != null)
                      buildToolItem(
                        value: 'story_state',
                        icon: Icons.auto_graph_rounded,
                        label: '剧情状态与关系变量档案',
                        badge: '变量',
                        tint: const Color(0xFF10B981),
                      ),
                    if (onOpenGroupTheater != null ||
                        onOpenWorldlineTree != null ||
                        onOpenContextCompiler != null ||
                        onOpenStoryState != null)
                      PopupMenuDivider(
                        height: 10,
                        thickness: 0.7,
                        color: tokens.glassBorder.withOpacityCompat(0.55),
                      ),
                    buildToolItem(
                      value: 'search',
                      icon: Icons.search_rounded,
                      label: '搜剧情关键词',
                    ),
                    buildToolItem(
                      value: 'bookmarks',
                      icon: Icons.bookmarks_rounded,
                      label: '金句书签集',
                      badge: '$bookmarkCount',
                      tint: const Color(0xFFF59E0B),
                    ),
                    buildToolItem(
                      value: 'checkpoints',
                      icon: Icons.flag_rounded,
                      label: 'Galgame 剧情存档 / 多世界线',
                      tint: tokens.secondaryAccent,
                    ),
                    if (onOpenPhonePeek != null)
                      buildToolItem(
                        value: 'phone_peek',
                        icon: Icons.smartphone_rounded,
                        label: '偷看 TA 的手机（私信/搜索/备忘录）',
                        badge: '查手机',
                        tint: const Color(0xFF0EA5E9),
                      ),
                    if (onOpenImpersonate != null)
                      buildToolItem(
                        value: 'impersonate',
                        icon: Icons.theater_comedy_outlined,
                        label: 'AI 替身代写（玩家视角接戏）',
                        badge: '替身',
                        tint: const Color(0xFF8B5CF6),
                      ),
                    if (onOpenChronicle != null)
                      buildToolItem(
                        value: 'chronicle',
                        icon: Icons.auto_stories_rounded,
                        label: '本场剧目场记本与好感曲线',
                        badge: '场记',
                        tint: const Color(0xFFEC4899),
                      ),
                    if (onOpenGiftDrawer != null)
                      buildToolItem(
                        value: 'gift_drawer',
                        icon: Icons.card_giftcard_rounded,
                        label: '随身行囊 · 角色赠礼互动',
                        badge: '赠礼',
                        tint: const Color(0xFFF59E0B),
                      ),
                    PopupMenuDivider(
                      height: 10,
                      thickness: 0.7,
                      color: tokens.glassBorder.withOpacityCompat(0.55),
                    ),
                    if (onOpenCardStatusHud != null)
                      buildToolItem(
                        value: 'card_status_hud',
                        icon: Icons.dashboard_customize_rounded,
                        label: '角色状态栏与卡内扩展',
                        badge: 'HUD',
                        tint: const Color(0xFFFB7299),
                      ),
                    if (onOpenMemoryVault != null)
                      buildToolItem(
                        value: 'memory_vault',
                        icon: Icons.auto_awesome_motion_rounded,
                        label: '记忆工坊 · 压缩上下文（导演适配）',
                        badge: '记忆',
                        tint: const Color(0xFF8B5CF6),
                      ),
                    if (onOpenRegexWorkshop != null)
                      buildToolItem(
                        value: 'regex_workshop',
                        icon: Icons.find_replace_rounded,
                        label: '正则工坊（展示/提示词分离）',
                        badge: 'Regex',
                        tint: const Color(0xFF06B6D4),
                      ),
                    if (onImportJsonl != null)
                      buildToolItem(
                        value: 'import_jsonl',
                        icon: Icons.file_upload_outlined,
                        label: '导入 SillyTavern 聊天记录',
                        badge: '.jsonl',
                        tint: const Color(0xFF38BDF8),
                      ),
                    buildToolItem(
                      value: 'export_novel',
                      icon: Icons.auto_stories_rounded,
                      label: '导出轻小说 / .jsonl 存档',
                      badge: 'JSONL',
                    ),
                    buildToolItem(
                      value: 'export_png',
                      icon: Icons.download_for_offline_outlined,
                      label: '导出标准 PNG 角色卡',
                      badge: 'V2',
                    ),
                  ];
                },
                child: Container(
                  width: btnExtent,
                  height: btnExtent,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tokens.surfaceElevated.withOpacityCompat(0.65),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: tokens.glassBorder.withOpacityCompat(0.85),
                    ),
                  ),
                  child: Icon(
                    Icons.auto_awesome_mosaic_rounded,
                    size: isTouchTablet ? 18 : 16,
                    color: character.accentColor,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: switch (prefs.readingMode) {
                  ReadingMode.immersive => '当前：沉浸小说模式（点击切现代气泡）',
                  ReadingMode.bubble => '当前：现代气泡模式（点击切 Galgame 视觉小说）',
                  ReadingMode.galgame => '当前：Galgame 视觉小说模式（点击切沉浸小说）',
                },
                visualDensity: VisualDensity.compact,
                constraints: BoxConstraints.tightFor(
                  width: btnExtent,
                  height: btnExtent,
                ),
                padding: EdgeInsets.zero,
                onPressed: onToggleReadingMode,
                icon: Icon(
                  switch (prefs.readingMode) {
                    ReadingMode.immersive => Icons.auto_stories_rounded,
                    ReadingMode.bubble => Icons.chat_bubble_outline_rounded,
                    ReadingMode.galgame => Icons.theater_comedy_rounded,
                  },
                  size: isTouchTablet ? 19.5 : 18,
                  color: prefs.readingMode == ReadingMode.galgame
                      ? character.accentColor
                      : tokens.primaryText,
                ),
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: showInspector ? '收起右侧控制台' : '展开右侧会话与世界书控制台',
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const Key('desktop_chat_inspector_btn'),
                    onTap: onToggleInspector,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: btnExtent,
                      height: btnExtent,
                      decoration: BoxDecoration(
                        color: showInspector
                            ? readableHeaderAccent.withOpacityCompat(
                                tokens.isDark ? 0.22 : 0.14,
                              )
                            : tokens.surfaceGlass.withOpacityCompat(0.55),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: showInspector
                              ? readableHeaderAccent.withOpacityCompat(0.48)
                              : tokens.glassBorder,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.tune_rounded,
                        size: isTouchTablet ? 19 : 17.5,
                        color: showInspector
                            ? readableHeaderAccent
                            : tokens.primaryText,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

enum _HeaderGlyphKind { sidebar, crystal, cinema, showcase, palette }

/// 桌面聊天室顶栏高定迷你微光胶囊（严格 30px 等高 + 零字体依赖高精度矢量图标 + 平板紧凑纯图标自适应）
class _HeaderActionPill extends StatefulWidget {
  const _HeaderActionPill({
    super.key,
    required this.tooltip,
    required this.glyph,
    required this.label,
    required this.active,
    required this.accentColor,
    required this.onTap,
    this.compactIconOnly = false,
  });

  final String tooltip;
  final _HeaderGlyphKind glyph;
  final String label;
  final bool active;
  final Color accentColor;
  final VoidCallback onTap;
  final bool compactIconOnly;

  @override
  State<_HeaderActionPill> createState() => _HeaderActionPillState();
}

class _HeaderActionPillState extends State<_HeaderActionPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isTouchTablet = TavernAdaptiveMetrics.of(context).isTouchTablet;
    final pillH = isTouchTablet ? 36.0 : 32.0;
    final highlight = widget.active || _hovered;
    final iconColor = highlight ? widget.accentColor : tokens.primaryText;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            height: pillH,
            constraints: BoxConstraints(minWidth: pillH),
            padding: EdgeInsets.symmetric(
              horizontal: widget.compactIconOnly ? 0 : 10.5,
            ),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: widget.active
                  ? widget.accentColor.withOpacityCompat(
                      tokens.isDark ? 0.24 : 0.16,
                    )
                  : (_hovered
                      ? widget.accentColor.withOpacityCompat(0.12)
                      : tokens.surfaceGlass.withOpacityCompat(0.65)),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: highlight
                    ? widget.accentColor.withOpacityCompat(
                        widget.active ? 0.65 : 0.45,
                      )
                    : tokens.glassBorder,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                CustomPaint(
                  size: const Size(13, 13),
                  painter: _HeaderVectorIconPainter(
                    kind: widget.glyph,
                    color: iconColor,
                    filled: widget.active,
                  ),
                ),
                if (!widget.compactIconOnly) ...[
                  const SizedBox(width: 4.5),
                  Text(
                    widget.label,
                    maxLines: 1,
                    softWrap: false,
                    strutStyle: const StrutStyle(
                      fontSize: 12.2,
                      height: 1.0,
                      forceStrutHeight: true,
                    ),
                    style: TextStyle(
                      fontSize: 12.2,
                      height: 1.0,
                      fontWeight:
                          widget.active ? FontWeight.w700 : FontWeight.w600,
                      color: tokens.primaryText,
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

/// 零字体依赖高精度 13px 线性矢量微图标（彻底规避浏览器旧版 MaterialIcons 字体缓存造成的图标隐形与偏位）
class _HeaderVectorIconPainter extends CustomPainter {
  const _HeaderVectorIconPainter({
    required this.kind,
    required this.color,
    this.filled = false,
  });

  final _HeaderGlyphKind kind;
  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.45
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    switch (kind) {
      case _HeaderGlyphKind.sidebar:
        final outer = RRect.fromRectAndRadius(
          Rect.fromLTWH(1, 1.5, w - 2, h - 3),
          const Radius.circular(2.6),
        );
        canvas.drawRRect(outer, stroke);
        final divX = w * 0.40;
        canvas.drawLine(Offset(divX, 2), Offset(divX, h - 2), stroke);
        if (filled) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(2.4, 3.0, divX - 3.6, h - 6.0),
              const Radius.circular(1.0),
            ),
            Paint()..color = color.withOpacityCompat(0.55),
          );
        }
      case _HeaderGlyphKind.crystal:
        // 四芒星钻 + 晶莹内光，象征水晶清透
        final cx = w * 0.5;
        final cy = h * 0.5;
        final r = w * 0.45;
        final star = Path()
          ..moveTo(cx, cy - r)
          ..quadraticBezierTo(cx, cy, cx + r, cy)
          ..quadraticBezierTo(cx, cy, cx, cy + r)
          ..quadraticBezierTo(cx, cy, cx - r, cy)
          ..quadraticBezierTo(cx, cy, cx, cy - r)
          ..close();
        if (filled) {
          canvas.drawPath(star, fill);
        } else {
          canvas.drawPath(star, stroke);
        }
      case _HeaderGlyphKind.cinema:
        // 宽屏 16:9 双框展幕图标
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(0.9, 2.2, w - 1.8, h - 4.4),
          const Radius.circular(2.2),
        );
        canvas.drawRRect(rect, stroke);
        canvas.drawLine(
          Offset(w * 0.42, 2.6),
          Offset(w * 0.42, h - 2.6),
          stroke,
        );
        if (filled) {
          canvas.drawRect(
            Rect.fromLTWH(2.0, 3.4, w * 0.42 - 2.8, h - 6.8),
            Paint()..color = color.withOpacityCompat(0.45),
          );
        }
      case _HeaderGlyphKind.showcase:
        // 无界纯享取景四角框 + 中心星点
        final pad = 1.2;
        final arm = w * 0.28;
        // 左上
        canvas.drawPath(
          Path()
            ..moveTo(pad, pad + arm)
            ..lineTo(pad, pad)
            ..lineTo(pad + arm, pad),
          stroke,
        );
        // 右上
        canvas.drawPath(
          Path()
            ..moveTo(w - pad - arm, pad)
            ..lineTo(w - pad, pad)
            ..lineTo(w - pad, pad + arm),
          stroke,
        );
        // 右下
        canvas.drawPath(
          Path()
            ..moveTo(w - pad, h - pad - arm)
            ..lineTo(w - pad, h - pad)
            ..lineTo(w - pad - arm, h - pad),
          stroke,
        );
        // 左下
        canvas.drawPath(
          Path()
            ..moveTo(pad + arm, h - pad)
            ..lineTo(pad, h - pad)
            ..lineTo(pad, h - pad - arm),
          stroke,
        );
        canvas.drawCircle(Offset(w * 0.5, h * 0.5), 1.45, fill);
      case _HeaderGlyphKind.palette:
        // 精致圆环调色宝石图标
        final center = Offset(w * 0.5, h * 0.5);
        canvas.drawCircle(center, w * 0.42, stroke);
        canvas.drawCircle(Offset(w * 0.36, h * 0.40), 1.05, fill);
        canvas.drawCircle(Offset(w * 0.62, h * 0.38), 1.05, fill);
        canvas.drawCircle(Offset(w * 0.52, h * 0.64), 1.15, fill);
    }
  }

  @override
  bool shouldRepaint(covariant _HeaderVectorIconPainter oldDelegate) =>
      oldDelegate.kind != kind ||
      oldDelegate.color != color ||
      oldDelegate.filled != filled;
}

/// 桌面聊天室顶部「最近活跃旅伴」速切胶囊条（不退大厅一键在多位角色间秒切）
class _DesktopRecentCompanionsStrip extends StatelessWidget {
  const _DesktopRecentCompanionsStrip({
    required this.activeCharacterId,
    required this.allCharacters,
    required this.recentIds,
    required this.pinnedIds,
    required this.onSelectCharacter,
    this.onCollapse,
  });

  final String activeCharacterId;
  final List<CharacterCardModel> allCharacters;
  final List<String> recentIds;
  final List<String> pinnedIds;
  final ValueChanged<String> onSelectCharacter;
  final VoidCallback? onCollapse;

  List<CharacterCardModel> _orderedCompanions() {
    final byId = {for (final c in allCharacters) c.id: c};
    final out = <CharacterCardModel>[];
    final seen = <String>{};
    void addById(String id) {
      final c = byId[id];
      if (c != null && seen.add(c.id)) {
        out.add(c);
      }
    }

    addById(activeCharacterId);
    for (final id in recentIds) {
      addById(id);
      if (out.length >= 7) return out;
    }
    for (final id in pinnedIds) {
      addById(id);
      if (out.length >= 7) return out;
    }
    for (final c in allCharacters) {
      if (seen.add(c.id)) {
        out.add(c);
      }
      if (out.length >= 7) break;
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final items = _orderedCompanions();
    if (items.length <= 1) return const SizedBox.shrink();

    return Container(
      key: const Key('desktop_recent_companions_strip'),
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final c = items[index];
                final active = c.id == activeCharacterId;
                return Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => onSelectCharacter(c.id),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.fromLTRB(4, 3, 10, 3),
                      decoration: BoxDecoration(
                        color: active
                            ? c.accentColor.withOpacityCompat(0.22)
                            : tokens.surfaceElevated.withOpacityCompat(0.55),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: active
                              ? c.accentColor.withOpacityCompat(0.75)
                              : tokens.glassBorder.withOpacityCompat(0.7),
                          width: active ? 1.15 : 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipOval(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: TavernPortraitImage(
                                source: c.avatarMediaSource ??
                                    TavernPortraitImage.seraphinaPortrait,
                                portraitType: PortraitMediaType.image,
                                enableVideo: false,
                                enableLive2d: false,
                                maxDecodeWidth: 96,
                                fallbackColors: c.themeColors,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 88),
                            child: Text(
                              c.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight:
                                    active ? FontWeight.w700 : FontWeight.w500,
                                color: active
                                    ? tokens.primaryText
                                    : tokens.secondaryText,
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
          if (onCollapse != null) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: '收起旅伴速切条',
              child: InkWell(
                key: const Key('desktop_recent_companions_collapse_btn'),
                borderRadius: BorderRadius.circular(999),
                onTap: onCollapse,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.keyboard_arrow_up_rounded,
                    size: 18,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
