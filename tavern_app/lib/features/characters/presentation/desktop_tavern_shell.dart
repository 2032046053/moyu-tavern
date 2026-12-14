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

/// 墨屿酒馆 · 电脑桌面端华丽剧场版控制台外壳（宽度 >= 960 自动启用）
/// 与手机 App 端 100% 共享账号、角色、世界书、对话记录、钱包与装扮偏好数据。
class DesktopTavernShell extends ConsumerStatefulWidget {
  const DesktopTavernShell({
    super.key,
    required this.activeTabIndex,
    required this.onSelectTab,
    required this.onShowCharacterActions,
  });

  final int activeTabIndex; // 0: 酒馆大厅, 1: 世界书库, 2: 个性装扮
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

  Future<void> _importCharacterCardFromDesktop() async {
    if (_importingCard) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['png', 'json'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _importingCard = true);
      final created = await ref
          .read(characterListProvider.notifier)
          .importCharacterCardFile(bytes, filename: file.name);
      if (!mounted) return;
      setState(() => _spotlightCharId = created.id);
      widget.onSelectTab(0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导入角色卡「${created.name}」并同步至云端书架')),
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
                    GestureDetector(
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
                          filterQuality: FilterQuality.medium,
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
                                      GestureDetector(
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
                                  child: GestureDetector(
                                    onTap: () => context.push('/wallet'),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tokens.surfaceElevated
                                            .withOpacityCompat(0.85),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: tokens.glassBorder,
                                        ),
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
                    badge: isWindowsDesktopApp ? 'Alt+1' : 'HALL',
                    selected: activeTabIndex == 0,
                    collapsed: collapsed,
                    onTap: () => onSelectTab(0),
                  ),
                  _RailNavButton(
                    key: const Key('desktop_rail_nav_worldbook'),
                    glyph: TavernVectorGlyph.worldbook,
                    iconKey: const Key('desktop_rail_icon_worldbook'),
                    label: '世界书库',
                    badge: isWindowsDesktopApp ? 'Alt+2' : null,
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
                    key: const Key('desktop_rail_nav_model_hub'),
                    glyph: TavernVectorGlyph.modelHub,
                    iconKey: const Key('desktop_rail_icon_model_hub'),
                    label: '模型与语音',
                    badge: (user?.enabledSavedLlmModels.isNotEmpty ?? false)
                        ? '${user!.enabledSavedLlmModels.length}启'
                        : (isWindowsDesktopApp ? 'Ctrl+M' : 'API'),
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
                    badge: isWindowsDesktopApp ? 'Ctrl+,' : null,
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
    this.iconKey,
    required this.label,
    required this.selected,
    required this.collapsed,
    required this.onTap,
    this.badge,
  });

  final TavernVectorGlyph glyph;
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
                          GestureDetector(
                            onTap: onClearSearch,
                            child: Icon(
                              Icons.cancel_rounded,
                              size: 15,
                              color: tokens.secondaryText,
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
    this.onTogglePin,
    required this.onMoreTap,
  });

  final CharacterCardModel character;
  final bool focused;
  final bool pinned;
  final bool useStudioTiltFx;
  final VoidCallback onHover;
  final VoidCallback onTap;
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
      final selected = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        items: [
          const PopupMenuItem<String>(
            value: 'chat',
            child: Row(
              children: [
                Icon(Icons.chat_bubble_outline_rounded, size: 17),
                SizedBox(width: 8),
                Text('进入沉浸对话'),
              ],
            ),
          ),
          if (widget.onTogglePin != null)
            PopupMenuItem<String>(
              value: 'pin',
              child: Row(
                children: [
                  Icon(
                    widget.pinned
                        ? Icons.star_border_rounded
                        : Icons.star_rounded,
                    size: 17,
                  ),
                  const SizedBox(width: 8),
                  Text(widget.pinned ? '取消大厅置顶' : '星标置顶到大厅前排'),
                ],
              ),
            ),
          if (c.isCustom)
            const PopupMenuItem<String>(
              value: 'edit',
              child: Row(
                children: [
                  Icon(Icons.edit_outlined, size: 17),
                  SizedBox(width: 8),
                  Text('编辑角色设定'),
                ],
              ),
            ),
          const PopupMenuItem<String>(
            value: 'export_png',
            child: Row(
              children: [
                Icon(Icons.download_for_offline_outlined, size: 17),
                SizedBox(width: 8),
                Text('导出标准 PNG 角色卡'),
              ],
            ),
          ),
          const PopupMenuItem<String>(
            value: 'copy_open',
            child: Row(
              children: [
                Icon(Icons.content_copy_rounded, size: 17),
                SizedBox(width: 8),
                Text('复制开场白'),
              ],
            ),
          ),
          const PopupMenuDivider(height: 6),
          const PopupMenuItem<String>(
            value: 'more',
            child: Row(
              children: [
                Icon(Icons.more_horiz_rounded, size: 17),
                SizedBox(width: 8),
                Text('更多操作 / 管理'),
              ],
            ),
          ),
        ],
      );
      if (!mounted || selected == null) return;
      switch (selected) {
        case 'chat':
          widget.onTap();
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
            if (!mounted) return;
            if (saved != null) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已导出标准 PNG 角色卡：$saved')),
              );
            }
          } catch (e) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('导出角色卡失败：$e')),
            );
          }
          break;
        case 'copy_open':
          await Clipboard.setData(ClipboardData(text: c.openingMessage));
          if (!mounted) return;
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
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: character.accentColor,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: onEnterChat,
                        icon: const Icon(Icons.forum_rounded, size: 18),
                        label: Text(
                          '推门与「${character.name}」对话',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.4,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.15,
                          ),
                        ),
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
