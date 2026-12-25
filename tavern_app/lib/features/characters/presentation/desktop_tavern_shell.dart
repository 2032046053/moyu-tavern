import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/platform/desktop_window_helper.dart';
import '../../../core/platform/desktop_workspace_prefs.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/desktop_studio_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/two_factor_sheet.dart';
import '../../auth/presentation/user_profile_sheet.dart';
import '../../companion/presentation/companion_controller.dart';
import '../../companion/presentation/companion_list_view.dart';
import '../../settings/presentation/client_download_sheet.dart';
import '../../settings/presentation/community_contact_sheet.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/theme_garb_store_view.dart';
import '../../worldbook/presentation/worldbook_controller.dart';
import '../../worldbook/presentation/worldbook_library_view.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';
import '../domain/character_card_exporter.dart';
import '../domain/portrait_media.dart';
import 'desktop_studio_modules.dart';

part 'desktop_tavern_chrome_widgets.dart';
part 'desktop_tavern_lobby_cards.dart';

/// 墨屿酒馆 · 电脑桌面端华丽剧场版控制台外壳（宽度 >= 960 自动启用）
/// 与手机 App 端 100% 共享账号、角色、世界书、对话记录、钱包与装扮偏好数据。
class DesktopTavernShell extends ConsumerStatefulWidget {
  const DesktopTavernShell({
    super.key,
    required this.activeTabIndex,
    required this.onSelectTab,
    required this.onShowCharacterActions,
  });

  final int activeTabIndex; // 0: 酒馆大厅, 1: 世界书库, 2: 个性装扮, 3: 伴侣好友
  final ValueChanged<int> onSelectTab;
  final ValueChanged<CharacterCardModel> onShowCharacterActions;

  @override
  ConsumerState<DesktopTavernShell> createState() => _DesktopTavernShellState();
}

class _DesktopTavernShellState extends ConsumerState<DesktopTavernShell> {
  bool? _manualSidebarCollapsed;
  final Set<int> _mountedTabs = <int>{0};
  bool? _autoSpotlightAvailable; // 40px 滞回防拉伸边界抖动（>=1220 显示，<1180 隐藏）
  bool _animateSpotlightTransition = false;
  Timer? _spotlightAnimTimer;
  String _selectedTag = '全部';
  bool _onlyPinnedFilter = false;
  String _searchQuery = '';
  String? _spotlightCharId;
  bool _importingCard = false;
  final ValueNotifier<Offset> _pointerParallaxNotifier =
      ValueNotifier<Offset>(Offset.zero);
  final TextEditingController _searchCtrl = TextEditingController();

  // 缓存大厅过滤与排序结果，窗口拖拽拉伸每帧 O(1) 复用，杜绝逐像素全表重排
  List<CharacterCardModel>? _cachedSourceChars;
  String? _cachedTagKey;
  bool? _cachedOnlyPinned;
  String? _cachedQuery;
  DesktopMediaFilter? _cachedMediaFilter;
  DesktopHallSortMode? _cachedSortMode;
  List<String>? _cachedPinnedIds;
  List<String>? _cachedRecentIds;
  List<String> _cachedAllTags = const <String>['全部'];
  Map<String, int> _cachedTagCounts = const <String, int>{'全部': 0};
  int _cachedDynamicTotal = 0;
  int _cachedPinnedTotal = 0;
  List<CharacterCardModel> _cachedFiltered = const <CharacterCardModel>[];

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  void _triggerSpotlightAnimation() {
    _spotlightAnimTimer?.cancel();
    _animateSpotlightTransition = true;
    _spotlightAnimTimer = Timer(const Duration(milliseconds: 260), () {
      _spotlightAnimTimer = null;
      _animateSpotlightTransition = false;
    });
  }

  void _ensureHallCatalogCache({
    required List<CharacterCardModel> characters,
    required DesktopWorkspacePrefs desktopPrefs,
  }) {
    final q = _searchQuery.trim().toLowerCase();
    final same = identical(_cachedSourceChars, characters) &&
        _cachedTagKey == _selectedTag &&
        _cachedOnlyPinned == _onlyPinnedFilter &&
        _cachedQuery == q &&
        _cachedMediaFilter == desktopPrefs.mediaFilter &&
        _cachedSortMode == desktopPrefs.hallSortMode &&
        identical(_cachedPinnedIds, desktopPrefs.pinnedCharacterIds) &&
        identical(_cachedRecentIds, desktopPrefs.recentCharacterIds);
    if (same) return;

    final allTagsSet = <String>{'全部'};
    final tagCounts = <String, int>{'全部': characters.length};
    int dynamicTotal = 0;
    int pinnedTotal = 0;
    for (final c in characters) {
      if (c.effectivePortraitType.isDynamic) dynamicTotal++;
      if (desktopPrefs.isPinned(c.id)) pinnedTotal++;
      for (final t in c.tags) {
        allTagsSet.add(t);
        tagCounts[t] = (tagCounts[t] ?? 0) + 1;
      }
    }
    final allTags = allTagsSet.toList();
    if (!allTagsSet.contains(_selectedTag)) {
      _selectedTag = '全部';
    }

    final filtered = characters.where((c) {
      if (isWindowsDesktopApp &&
          _onlyPinnedFilter &&
          !desktopPrefs.isPinned(c.id)) {
        return false;
      }
      if (isWindowsDesktopApp) {
        final isDyn = c.effectivePortraitType.isDynamic;
        if (desktopPrefs.mediaFilter == DesktopMediaFilter.dynamicOnly &&
            !isDyn) {
          return false;
        }
        if (desktopPrefs.mediaFilter == DesktopMediaFilter.staticOnly &&
            isDyn) {
          return false;
        }
      }
      final matchesTag =
          _selectedTag == '全部' || c.tags.contains(_selectedTag);
      if (!matchesTag) return false;
      if (q.isEmpty) return true;
      return c.name.toLowerCase().contains(q) ||
          c.title.toLowerCase().contains(q) ||
          c.tagline.toLowerCase().contains(q) ||
          c.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();

    if (isWindowsDesktopApp) {
      switch (desktopPrefs.hallSortMode) {
        case DesktopHallSortMode.pinnedRecent:
          filtered.sort((a, b) {
            final pa = desktopPrefs.isPinned(a.id) ? 0 : 1;
            final pb = desktopPrefs.isPinned(b.id) ? 0 : 1;
            if (pa != pb) return pa.compareTo(pb);
            final ra = desktopPrefs.recentCharacterIds.indexOf(a.id);
            final rb = desktopPrefs.recentCharacterIds.indexOf(b.id);
            if (ra != -1 || rb != -1) {
              if (ra == -1) return 1;
              if (rb == -1) return -1;
              return ra.compareTo(rb);
            }
            return 0;
          });
        case DesktopHallSortMode.newest:
          filtered.sort((a, b) {
            final ca = a.isCustom ? 0 : 1;
            final cb = b.isCustom ? 0 : 1;
            if (ca != cb) return ca.compareTo(cb);
            return b.id.compareTo(a.id);
          });
        case DesktopHallSortMode.name:
          filtered.sort((a, b) => a.name.compareTo(b.name));
      }
    }

    _cachedSourceChars = characters;
    _cachedTagKey = _selectedTag;
    _cachedOnlyPinned = _onlyPinnedFilter;
    _cachedQuery = q;
    _cachedMediaFilter = desktopPrefs.mediaFilter;
    _cachedSortMode = desktopPrefs.hallSortMode;
    _cachedPinnedIds = desktopPrefs.pinnedCharacterIds;
    _cachedRecentIds = desktopPrefs.recentCharacterIds;
    _cachedAllTags = allTags;
    _cachedTagCounts = tagCounts;
    _cachedDynamicTotal = dynamicTotal;
    _cachedPinnedTotal = pinnedTotal;
    _cachedFiltered = filtered;
  }

  @override
  void initState() {
    super.initState();
    _mountedTabs.add(widget.activeTabIndex);
  }

  @override
  void didUpdateWidget(covariant DesktopTavernShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _mountedTabs.add(widget.activeTabIndex);
  }

  @override
  void dispose() {
    _spotlightAnimTimer?.cancel();
    _pointerParallaxNotifier.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _greetingText() {
    final h = DateTime.now().hour;
    if (h < 6) return '深夜酒馆 · 灯火犹温';
    if (h < 11) return '早安旅人 · 晨光初照';
    if (h < 18) return '午后茶歇 · 静候赴约';
    return '夜幕低垂 · 酒馆已亮灯';
  }

  Future<void> _openCompanionFor(CharacterCardModel target) async {
    await ref.read(companionDirectoryProvider.notifier).addFriend(target);
    if (!mounted) return;
    context.push('/companion/${target.id}');
  }

  Future<void> _importCharacterCardFromDesktop() async {
    if (_importingCard) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['png', 'json', 'charx'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _importingCard = true);
      final imported = await ref
          .read(characterListProvider.notifier)
          .importCharacterCardFileWithResult(bytes, filename: file.name);
      if (!mounted) return;
      final created = imported.character;
      setState(() => _spotlightCharId = created.id);
      widget.onSelectTab(0);
      final wbNote = imported.hasCompanionWorldbook
          ? '，并同步导入配套世界书《${imported.worldbookTitle}》（${imported.worldbookEntries} 条设定）'
          : '并同步至云端书架';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导入角色卡「${created.name}」$wbNote')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入角色卡失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() => _importingCard = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final desktopPrefs = ref.watch(desktopWorkspacePrefsProvider);
    final desktopPrefsCtrl = ref.read(desktopWorkspacePrefsProvider.notifier);
    final user = ref.watch(authControllerProvider).user;
    final characters = ref.watch(characterListProvider);
    final companionCount =
        ref.watch(companionDirectoryProvider).companions.length;
    final libState = ref.watch(worldbookLibraryProvider);
    final ownedBooks = libState.booksForUser(user?.id ?? 'u_guest').length;
    final size = MediaQuery.sizeOf(context);
    final isCompactDesktop = isCompactDesktopLayout(context);
    final isNarrowWindowsDesktop =
        isWindowsDesktopApp && size.width < kDesktopTavernBreakpoint;
    final effectiveSidebarCollapsed = isNarrowWindowsDesktop
        ? true
        : (_manualSidebarCollapsed ??
            (isWindowsDesktopApp
                ? desktopPrefs.railCollapsed
                : isCompactDesktop));
    final shellPad = isCompactDesktop ? 10.0 : (isWindowsDesktopApp ? 10.0 : 14.0);
    if (_autoSpotlightAvailable == null) {
      _autoSpotlightAvailable = size.width >= 1220;
    } else if (size.width >= 1220) {
      _autoSpotlightAvailable = true;
    } else if (size.width < 1180) {
      _autoSpotlightAvailable = false;
    }
    final canShowSpotlight = widget.activeTabIndex == 0 &&
        _autoSpotlightAvailable! &&
        characters.isNotEmpty;
    final showSpotlight = canShowSpotlight &&
        (!isWindowsDesktopApp || desktopPrefs.spotlightOpen);
    final stardustDensity = switch (desktopPrefs.fxProfile) {
      DesktopFxProfile.cinematic => 28,
      DesktopFxProfile.balanced => 14,
      DesktopFxProfile.calm => 0,
    };
    // 当主题自带全屏粒子特效（樱吹雪/星尘/光羽等）已在运行时，避免两套全屏 60fps 粒子引擎叠加耗 GPU
    final hasThemeParticles = prefs.preset.ambientEffect != ThemeAmbientEffectType.none &&
        prefs.effectLevel != AmbientEffectLevel.minimal;
    final showStandaloneStardust =
        isWindowsDesktopApp && stardustDensity > 0 && !hasThemeParticles;

    // 计算当前聚焦角色，用于双比例立绘联动：卡片/聚光台播 9:16 正常竖版，背后桌面大厅自动联动切 16:9 横版大背景
    CharacterCardModel? activeSpotlightChar;
    if (characters.isNotEmpty) {
      activeSpotlightChar = characters.firstWhere(
        (c) => c.id == _spotlightCharId,
        orElse: () => characters.first,
      );
    }
    final linkedHallWideBg = widget.activeTabIndex == 0 &&
            (prefs.customHomeBackgroundUrl?.trim().isEmpty ?? true)
        ? activeSpotlightChar?.desktopWideBackdropSource
        : null;
    final linkedHallWideMeta = linkedHallWideBg != null
        ? activeSpotlightChar?.desktopWideBackdropMeta
        : null;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyP, alt: true): () {
          HapticFeedback.selectionClick();
          showDesktopThemePaletteDialog(
            context,
            currentPreset: prefs.preset,
            onSelectPreset: prefsNotifier.setPreset,
            currentEffectLevel: prefs.effectLevel,
            onSelectEffectLevel: prefsNotifier.setEffectLevel,
          );
        },
        const SingleActivator(LogicalKeyboardKey.keyB, alt: true): () {
          HapticFeedback.selectionClick();
          setState(
            () => _manualSidebarCollapsed = !effectiveSidebarCollapsed,
          );
        },
        const SingleActivator(LogicalKeyboardKey.digit1, alt: true): () =>
            widget.onSelectTab(0),
        const SingleActivator(LogicalKeyboardKey.digit2, alt: true): () =>
            widget.onSelectTab(1),
        const SingleActivator(LogicalKeyboardKey.digit3, alt: true): () =>
            widget.onSelectTab(2),
        const SingleActivator(LogicalKeyboardKey.digit4, alt: true): () =>
            widget.onSelectTab(3),
      },
      child: Scaffold(
      key: const Key('desktop_tavern_shell'),
      backgroundColor: tokens.scaffoldBg,
      body: DesktopCursorAuraOverlay(
        primaryColor: tokens.accent,
        secondaryColor: tokens.secondaryAccent,
        isDark: tokens.isDark,
        effectLevel: prefs.effectLevel,
        child: MouseRegion(
          onHover: !_isWidgetTest
              ? (event) {
                  if (desktopResizingNotifier.value ||
                      size.width <= 0 ||
                      size.height <= 0) {
                    return;
                  }
                  final nx = ((event.position.dx / size.width) - 0.5) * 2.0;
                  final ny = ((event.position.dy / size.height) - 0.5) * 2.0;
                  final prev = _pointerParallaxNotifier.value;
                  if ((nx - prev.dx).abs() > 0.03 ||
                      (ny - prev.dy).abs() > 0.03) {
                    // 使用 ValueNotifier 局部刷新背景视差，绝不触发整个桌面外壳全树 rebuild
                    _pointerParallaxNotifier.value = Offset(nx, ny);
                  }
                }
              : null,
          onExit: (_) {
            if (_pointerParallaxNotifier.value != Offset.zero) {
              _pointerParallaxNotifier.value = Offset.zero;
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. 桌面端全屏 1080P 高清主题壁纸 / 聚焦角色 16:9 横版大立绘自动联动 + 溶图转场 + 呼吸极光 + 鼠标 3D 视差
              ValueListenableBuilder<Offset>(
                valueListenable: _pointerParallaxNotifier,
                builder: (context, parallax, _) => _DesktopCinemaBackdrop(
                  preset: prefs.preset,
                  customBackgroundUrl: prefs.customHomeBackgroundUrl,
                  customBackgroundMeta: prefs.backgroundMetaByKey['home'],
                  linkedWideBackdropUrl: linkedHallWideBg,
                  linkedWideBackdropMeta: linkedHallWideMeta,
                  dimOpacity: prefs.backdropDim,
                  effectLevel: prefs.effectLevel,
                  enableBreathing: prefs.portraitBreathing,
                  parallax: parallax,
                ),
              ),

              // 1.5 Windows 原生桌面端专属 GPU 三层景深星尘视差舞台（仅在主题无自带粒子时启用，避免双层 60fps 粒子叠加）
              if (showStandaloneStardust)
                ValueListenableBuilder<Offset>(
                  valueListenable: _pointerParallaxNotifier,
                  builder: (context, parallax, _) => DesktopAmbientStardustStage(
                    primaryColor: tokens.accent,
                    secondaryColor: tokens.secondaryAccent,
                    isDark: tokens.isDark,
                    parallax: parallax,
                    density: stardustDensity,
                    enabled: true,
                  ),
                ),

              // 2. 悬浮四区玻璃桌面舞台（960~1179px 平板横屏自动紧凑留白并默认折叠左翼轨）
              SafeArea(
                child: Padding(
                  padding: EdgeInsets.all(shellPad),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 左翼：悬浮琉璃导航侧栏（可折叠为 76px 极简图标栏）
                      _DesktopNavRail(
                        collapsed: effectiveSidebarCollapsed,
                        activeTabIndex: widget.activeTabIndex,
                        companionCount: companionCount,
                        user: user,
                        prefs: prefs,
                        onToggleCollapse: () {
                          HapticFeedback.selectionClick();
                          final next = !effectiveSidebarCollapsed;
                          setState(() => _manualSidebarCollapsed = next);
                          if (isWindowsDesktopApp) {
                            desktopPrefsCtrl.setRailCollapsed(next);
                          }
                        },
                        onSelectTab: (idx) {
                          HapticFeedback.selectionClick();
                          widget.onSelectTab(idx);
                        },
                        onOpenProfile: () => showUserProfileSheet(context),
                        onCycleStatus: () => ref
                            .read(authControllerProvider.notifier)
                            .cycleOnlineStatus(),
                        onOpenCommunity: () =>
                            showCommunityContactSheet(context, ref),
                        onOpen2fa: () => showTwoFactorSettingsSheet(context),
                        onLogout: () =>
                            ref.read(authControllerProvider.notifier).logout(),
                      ),

                      SizedBox(width: shellPad),

                      // 右侧主工作舞台（顶部指挥控制栏 + 主视图）
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 顶部极光琉璃控制顶栏
                            _DesktopTopCommandBar(
                              activeTabIndex: widget.activeTabIndex,
                              greeting: _greetingText(),
                              characterCount: characters.length,
                              companionCount: companionCount,
                              ownedBookCount: ownedBooks,
                              prefs: prefs,
                              searchController: _searchCtrl,
                              searchQuery: _searchQuery,
                              importingCard: _importingCard,
                              onSearchChanged: (v) =>
                                  setState(() => _searchQuery = v),
                              onClearSearch: () {
                                _searchCtrl.clear();
                                setState(() => _searchQuery = '');
                              },
                              onCycleEffect: () {
                                HapticFeedback.selectionClick();
                                final list = AmbientEffectLevel.values;
                                final next = list[
                                    (list.indexOf(prefs.effectLevel) + 1) %
                                        list.length];
                                prefsNotifier.setEffectLevel(next);
                              },
                              onCycleTheme: () {
                                HapticFeedback.selectionClick();
                                showDesktopThemePaletteDialog(
                                  context,
                                  currentPreset: prefs.preset,
                                  onSelectPreset: prefsNotifier.setPreset,
                                  currentEffectLevel: prefs.effectLevel,
                                  onSelectEffectLevel:
                                      prefsNotifier.setEffectLevel,
                                );
                              },
                              onOpenCustomBg: () => showCustomBackgroundSheet(
                                context,
                                initialScope: CustomBackgroundScope.home,
                              ),
                              onImportCard: _importCharacterCardFromDesktop,
                              onCreateCharacter: () =>
                                  context.push('/create-tavern'),
                            ),

                            SizedBox(height: shellPad),

                            // 主内容区（按需惰性挂载非活跃页签 + 仅活跃 Tab 驱动 Ticker，杜绝拉伸窗口时隐形 Tab 连带重排）
                            Expanded(
                              child: IndexedStack(
                                index: widget.activeTabIndex,
                                children: [
                                  TickerMode(
                                    enabled: widget.activeTabIndex == 0,
                                    child: _buildDesktopHallStage(
                                      context,
                                      viewportWidth: size.width,
                                      characters: characters,
                                      ownedBooks: ownedBooks,
                                      walletBalance: user?.walletBalance ?? 0.0,
                                      prefs: prefs,
                                      desktopPrefs: desktopPrefs,
                                      desktopPrefsCtrl: desktopPrefsCtrl,
                                      showSpotlight: showSpotlight,
                                      canShowSpotlight: canShowSpotlight,
                                      linkedHallWideBg: linkedHallWideBg,
                                    ),
                                  ),
                                  _mountedTabs.contains(1)
                                      ? TickerMode(
                                          enabled: widget.activeTabIndex == 1,
                                          child: const WorldbookLibraryView(),
                                        )
                                      : const SizedBox.shrink(),
                                  _mountedTabs.contains(2)
                                      ? TickerMode(
                                          enabled: widget.activeTabIndex == 2,
                                          child: const ThemeGarbStoreView(),
                                        )
                                      : const SizedBox.shrink(),
                                  _mountedTabs.contains(3)
                                      ? TickerMode(
                                          enabled: widget.activeTabIndex == 3,
                                          child: const CompanionListView(),
                                        )
                                      : const SizedBox.shrink(),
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

              // 3. 桌面端专属：主题换装星穹光波转场 + 顶部高定琉璃铭牌浮岛
              DesktopThemeTransitionOverlay(
                preset: prefs.preset,
                effectLevel: prefs.effectLevel,
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  /// 桌面端「酒馆大厅」主舞台：左侧迎宾横幅/电影主舞台 + 多维标签筛选控制台 + 多列 3D 流光海报网格，右侧可自由开关的角色聚光档案台
  Widget _buildDesktopHallStage(
    BuildContext context, {
    required double viewportWidth,
    required List<CharacterCardModel> characters,
    required int ownedBooks,
    required double walletBalance,
    required UiPreferences prefs,
    required DesktopWorkspacePrefs desktopPrefs,
    required DesktopWorkspacePrefsController desktopPrefsCtrl,
    required bool showSpotlight,
    required bool canShowSpotlight,
    String? linkedHallWideBg,
  }) {
    final tokens = context.tavernTokens;
    _ensureHallCatalogCache(
      characters: characters,
      desktopPrefs: desktopPrefs,
    );
    final allTags = _cachedAllTags;
    final tagCounts = _cachedTagCounts;
    final dynamicTotal = _cachedDynamicTotal;
    final pinnedTotal = _cachedPinnedTotal;
    final filtered = _cachedFiltered;

    CharacterCardModel? spotlightChar;
    if (filtered.isNotEmpty) {
      spotlightChar = filtered.firstWhere(
        (c) => c.id == _spotlightCharId,
        orElse: () => filtered.first,
      );
    } else if (characters.isNotEmpty) {
      spotlightChar = characters.first;
    }

    void enterChat(CharacterCardModel target) {
      if (isWindowsDesktopApp) {
        desktopPrefsCtrl.recordRecentCharacter(target.id);
      }
      context.push('/chat/${target.id}');
    }

    final useStudioCardFx = isWindowsDesktopApp &&
        desktopPrefs.fxProfile != DesktopFxProfile.calm;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 左侧主体：电影主舞台 + 多维标签筛选控制台 + 多列 3D 流光海报网格
        Expanded(
          child: LayoutBuilder(
            builder: (ctx, constraints) {
              final w = constraints.maxWidth;
              final int crossAxisCount;
              final double cardAspectRatio;
              final double gridGap;
              if (isWindowsDesktopApp) {
                switch (desktopPrefs.hallViewMode) {
                  case DesktopHallViewMode.cinema:
                    crossAxisCount = w >= 1220 ? 4 : (w >= 820 ? 3 : 2);
                    cardAspectRatio = 0.76;
                    gridGap = 18;
                  case DesktopHallViewMode.poster:
                    crossAxisCount =
                        w >= 1320 ? 5 : (w >= 980 ? 4 : (w >= 680 ? 3 : 2));
                    cardAspectRatio = 0.72;
                    gridGap = 15;
                  case DesktopHallViewMode.compact:
                    crossAxisCount =
                        w >= 1280 ? 6 : (w >= 960 ? 5 : (w >= 680 ? 4 : 3));
                    cardAspectRatio = 0.69;
                    gridGap = 12;
                }
              } else {
                crossAxisCount = w >= 1060 ? 4 : (w >= 720 ? 3 : 2);
                cardAspectRatio = 0.72;
                gridGap = 16;
              }
              final showHero = spotlightChar != null &&
                  (!isWindowsDesktopApp ||
                      desktopPrefs.hallViewMode !=
                          DesktopHallViewMode.compact);

              return CustomScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  // 顶部电影级迎宾主舞台（Windows 桌面端启用 2.0 胶片快切通透主舞台）
                  if (showHero)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: isWindowsDesktopApp
                            ? DesktopStudioHeroStage(
                                featured: spotlightChar,
                                reelCharacters: filtered.isNotEmpty
                                    ? filtered
                                    : characters,
                                isPinned:
                                    desktopPrefs.isPinned(spotlightChar.id),
                                characterCount: characters.length,
                                pinnedCount: pinnedTotal,
                                ownedBookCount: ownedBooks,
                                walletBalance: walletBalance,
                                preset: prefs.preset,
                                // Windows 端主舞台与全屏背景同源或不在大厅页时免重复解码同一路 2K 视频
                                enableBackdropVideo: widget.activeTabIndex == 0 &&
                                    (spotlightChar.desktopWideBackdropSource ==
                                            null ||
                                        spotlightChar.desktopWideBackdropSource !=
                                            linkedHallWideBg) &&
                                    (spotlightChar.desktopWideBackdropSource !=
                                        null),
                                onResumeChat: () => enterChat(spotlightChar!),
                                onTogglePin: () => desktopPrefsCtrl
                                    .togglePinCharacter(spotlightChar!.id),
                                onSelectReelCharacter: (item) {
                                  if (_spotlightCharId != item.id) {
                                    setState(() => _spotlightCharId = item.id);
                                  }
                                },
                                onImportCard: _importCharacterCardFromDesktop,
                                onOpenThemeStore: () => widget.onSelectTab(2),
                              )
                            : _DesktopHeroBanner(
                                featured: spotlightChar,
                                characterCount: characters.length,
                                ownedBookCount: ownedBooks,
                                walletBalance: walletBalance,
                                preset: prefs.preset,
                                onResumeChat: () => enterChat(spotlightChar!),
                                onImportCard: _importCharacterCardFromDesktop,
                                onOpenThemeStore: () => widget.onSelectTab(2),
                              ),
                      ),
                    ),

                  // 标签筛选与多维控制台（Windows 桌面端启用 2.0 全新琉璃控制台）
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: isWindowsDesktopApp
                          ? DesktopStudioFilterConsole(
                              allTags: allTags,
                              tagCounts: tagCounts,
                              selectedTag: _selectedTag,
                              onlyPinned: _onlyPinnedFilter,
                              pinnedCount: pinnedTotal,
                              dynamicCount: dynamicTotal,
                              totalFilteredCount: filtered.length,
                              mediaFilter: desktopPrefs.mediaFilter,
                              sortMode: desktopPrefs.hallSortMode,
                              viewMode: desktopPrefs.hallViewMode,
                              spotlightOpen: desktopPrefs.spotlightOpen,
                              canShowSpotlight: canShowSpotlight,
                              onSelectTag: (t) =>
                                  setState(() => _selectedTag = t),
                              onSelectPinnedOnly: (v) =>
                                  setState(() => _onlyPinnedFilter = v),
                              onSelectMediaFilter:
                                  desktopPrefsCtrl.setMediaFilter,
                              onSelectSortMode: desktopPrefsCtrl.setHallSortMode,
                              onSelectViewMode: desktopPrefsCtrl.setHallViewMode,
                              onToggleSpotlight: () {
                                _triggerSpotlightAnimation();
                                desktopPrefsCtrl.setSpotlightOpen(
                                  !desktopPrefs.spotlightOpen,
                                );
                              },
                            )
                          : Row(
                              children: [
                                Expanded(
                                  child: SizedBox(
                                    height: 34,
                                    child: ListView.separated(
                                      scrollDirection: Axis.horizontal,
                                      physics: const BouncingScrollPhysics(),
                                      itemCount: allTags.length,
                                      separatorBuilder: (_, __) =>
                                          const SizedBox(width: 8),
                                      itemBuilder: (context, index) {
                                        final tag = allTags[index];
                                        return TavernFilterPill(
                                          label: tag,
                                          selected: tag == _selectedTag,
                                          onTap: () => setState(
                                            () => _selectedTag = tag,
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  '共 ${filtered.length} 位酒馆旅伴',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),

                  // 空态或多列精装角色海报网格
                  if (filtered.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 72),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_off_rounded,
                                size: 42,
                                color: tokens.secondaryText
                                    .withOpacityCompat(0.55),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                _onlyPinnedFilter
                                    ? '还没有星标置顶的角色，点击任意角色卡右上角 ★ 即可快速收藏'
                                    : '没有找到匹配的酒馆角色，试试切换标签或清空搜索词',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              if (_onlyPinnedFilter ||
                                  desktopPrefs.mediaFilter !=
                                      DesktopMediaFilter.all ||
                                  _selectedTag != '全部') ...[
                                const SizedBox(height: 12),
                                OutlinedButton(
                                  onPressed: () {
                                    setState(() {
                                      _onlyPinnedFilter = false;
                                      _selectedTag = '全部';
                                    });
                                    desktopPrefsCtrl
                                        .setMediaFilter(DesktopMediaFilter.all);
                                  },
                                  child: const Text('重置全部筛选条件'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.only(bottom: 24),
                      sliver: SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: crossAxisCount,
                          mainAxisSpacing: gridGap,
                          crossAxisSpacing: gridGap,
                          childAspectRatio: cardAspectRatio,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final card = filtered[index];
                            final focused = spotlightChar?.id == card.id;
                            return _DesktopCharacterPosterCard(
                              character: card,
                              focused: focused && showSpotlight,
                              pinned: desktopPrefs.isPinned(card.id),
                              useStudioTiltFx: useStudioCardFx,
                              onHover: () {
                                if (_spotlightCharId != card.id) {
                                  setState(() => _spotlightCharId = card.id);
                                }
                              },
                              onTap: () => enterChat(card),
                              onOpenCompanion: () => _openCompanionFor(card),
                              onTogglePin: isWindowsDesktopApp
                                  ? () => desktopPrefsCtrl
                                      .togglePinCharacter(card.id)
                                  : null,
                              onMoreTap: () =>
                                  widget.onShowCharacterActions(card),
                            );
                          },
                          childCount: filtered.length,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),

        // 右侧常驻悬浮「角色立绘聚光档案台」（宽度随视口连续比例缩放零跳档；显式开关丝滑滑入，窗口缩放 1:1 零滞后）
        if (spotlightChar != null)
          TweenAnimationBuilder<double>(
            tween: Tween<double>(end: showSpotlight ? 1.0 : 0.0),
            duration: (_animateSpotlightTransition &&
                    !desktopResizingNotifier.value)
                ? const Duration(milliseconds: 220)
                : Duration.zero,
            curve: Curves.easeOutCubic,
            builder: (context, factor, child) {
              if (factor <= 0.001) {
                return const SizedBox.shrink();
              }
              return ClipRect(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  widthFactor: factor,
                  child: Opacity(
                    opacity: factor.clamp(0.0, 1.0),
                    child: child,
                  ),
                ),
              );
            },
            child: RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: SizedBox(
                  width: (viewportWidth * 0.23).clamp(300.0, 356.0),
                  child: _DesktopCharacterSpotlightPanel(
                    character: spotlightChar,
                    enableBreathing: prefs.portraitBreathing,
                    enableVideo: widget.activeTabIndex == 0,
                    blur: prefs.glassBlur,
                    isPinned: desktopPrefs.isPinned(spotlightChar.id),
                    onTogglePin: isWindowsDesktopApp
                        ? () => desktopPrefsCtrl
                            .togglePinCharacter(spotlightChar!.id)
                        : null,
                    onClosePanel: isWindowsDesktopApp
                        ? () {
                            _triggerSpotlightAnimation();
                            desktopPrefsCtrl.setSpotlightOpen(false);
                          }
                        : null,
                    onEnterChat: () => enterChat(spotlightChar!),
                    onEnterCompanion: () => _openCompanionFor(spotlightChar!),
                    onMoreActions: () =>
                        widget.onShowCharacterActions(spotlightChar!),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

