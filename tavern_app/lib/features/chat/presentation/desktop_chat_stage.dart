import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/platform/desktop_window_helper.dart';
import '../../../core/platform/desktop_workspace_prefs.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/desktop_studio_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../characters/domain/character_card_exporter.dart';
import '../../characters/domain/portrait_media.dart';
import '../../characters/presentation/widgets/portrait_import_sheet.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/model_switcher_sheet.dart';
import '../domain/chat_message.dart';
import 'chat_controller.dart';
import 'widgets/character_voice_sheet.dart';
import 'widgets/chat_input_bar.dart';
import 'widgets/chat_rp_tools_sheets.dart';
import 'widgets/message_item.dart';
import 'widgets/session_control_drawer.dart';

/// 墨屿酒馆 · 电脑桌面端三栏 Galgame 剧场聊天室（宽度 >= 960 自动启用）
/// - 左翼：无消息遮挡的角色动态/Live2D/2.5D微呼吸专属立绘舞台 + 实时好感度/地点/心境状态浮岛（可一键折叠）
/// - 中枢：黄金阅读宽度（<= 820px）通透毛玻璃剧情舞台 + 底部宽幅创作输入台
/// - 右翼：常驻可折叠的会话、世界书、记忆、预设与外观实时控制台（100% 复用 SessionControlDrawer）
class DesktopChatStage extends ConsumerStatefulWidget {
  const DesktopChatStage({
    super.key,
    required this.character,
    required this.live2dController,
  });

  final CharacterCardModel character;
  final TavernLive2dController live2dController;

  @override
  ConsumerState<DesktopChatStage> createState() => _DesktopChatStageState();
}

class _DesktopChatStageState extends ConsumerState<DesktopChatStage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _showPortraitWing = true;
  bool? _manualInspectorOpen; // null 表示超宽屏自动展开、标准宽屏默认折叠，手动点击后按用户偏好锁定
  bool _cinemaFocusMode = false; // 桌面端独占「影院巨幕聚焦模式」（右栏收起 + 左翼立绘扩宽至 37% 黄金大展台）
  bool _purePortraitShowcase = false; // 桌面端独占「纯享立绘写真模式」（隐去对话与侧栏，全屏大赏横版/竖版动态立绘）
  bool _crystalBackdropMode = true; // 桌面端独占「三栏清透琉璃模式」（调透中右栏与大背景遮罩，清晰透出背后 16:9 横版大立绘）
  double? _customPortraitWingWidth; // 拖拽分栏手柄后的自定义立绘舞台宽度（双击复位）
  bool? _autoInspectorVisible; // 超宽屏右侧控制面板 40px 滞回状态（>=1320 展开，<1280 收起，防拉伸边界抖动）
  bool _animateWingTransition = false;
  bool _animateInspectorTransition = false;
  Timer? _wingAnimTimer;
  Timer? _inspectorAnimTimer;
  final ValueNotifier<Offset> _pointerParallaxNotifier =
      ValueNotifier<Offset>(Offset.zero);
  final ScrollController _chatScrollController = ScrollController();
  bool _showScrollToBottom = false;

  // 阶段 C：剧情全文搜索 (Ctrl+F) + 金句书签
  bool _showSearchBar = false;
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  List<String> _searchMatchIds = const <String>[];
  int _activeSearchOrder = 0;
  Set<String> _bookmarkedIds = <String>{};

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  CharacterVoiceController? _voiceCtrl;

  void _onChatScroll() {
    if (!_chatScrollController.hasClients) return;
    final shouldShow = _chatScrollController.offset > 120;
    if (shouldShow != _showScrollToBottom && mounted) {
      setState(() => _showScrollToBottom = shouldShow);
    }
  }

  void _scrollToBottom() {
    if (!_chatScrollController.hasClients) return;
    _chatScrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _triggerWingAnimation() {
    _wingAnimTimer?.cancel();
    _animateWingTransition = true;
    _wingAnimTimer = Timer(const Duration(milliseconds: 280), () {
      _wingAnimTimer = null;
      _animateWingTransition = false;
    });
  }

  void _triggerInspectorAnimation() {
    _inspectorAnimTimer?.cancel();
    _animateInspectorTransition = true;
    _inspectorAnimTimer = Timer(const Duration(milliseconds: 260), () {
      _inspectorAnimTimer = null;
      _animateInspectorTransition = false;
    });
  }

  void _handleLiveDragEnd() {
    // 拖拽缩放结束后触发一次轻同步，清理临时保活的隐藏立绘翼
    if (!desktopLiveDragResizingNotifier.value && mounted) {
      setState(() {});
    }
  }

  bool _handleStageEscape() {
    if (!mounted) return false;
    if (_showSearchBar) {
      _closeSearchBar();
      return true;
    }
    if (!_purePortraitShowcase) return false;
    _exitPurePortraitIfActive();
    return true;
  }

  Future<void> _loadBookmarks() async {
    final ids = await ChatBookmarkStore.load(widget.character.id);
    if (mounted) {
      setState(() => _bookmarkedIds = ids);
    }
  }

  void _toggleBookmark(String messageId) {
    final next = Set<String>.from(_bookmarkedIds);
    final added = next.add(messageId);
    if (!added) next.remove(messageId);
    setState(() => _bookmarkedIds = next);
    unawaited(ChatBookmarkStore.save(widget.character.id, next));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(added ? '已收藏到本剧金句书签' : '已取消金句收藏')),
    );
  }

  void _openSearchBar() {
    setState(() => _showSearchBar = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _closeSearchBar() {
    setState(() {
      _showSearchBar = false;
      _searchCtrl.clear();
      _searchMatchIds = const <String>[];
      _activeSearchOrder = 0;
    });
  }

  void _updateSearchMatches(String query, List<ChatMessage> messages) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      setState(() {
        _searchMatchIds = const <String>[];
        _activeSearchOrder = 0;
      });
      return;
    }
    final hits = <String>[];
    for (final m in messages) {
      if (m.content.toLowerCase().contains(q)) {
        hits.add(m.id);
      }
    }
    setState(() {
      _searchMatchIds = hits;
      _activeSearchOrder = hits.isEmpty ? 0 : hits.length - 1;
    });
    if (hits.isNotEmpty) {
      _jumpToMessageId(hits.last, messages);
    }
  }

  void _stepSearchMatch(int delta, List<ChatMessage> messages) {
    if (_searchMatchIds.isEmpty) return;
    final nextOrder =
        (_activeSearchOrder + delta + _searchMatchIds.length) %
            _searchMatchIds.length;
    setState(() => _activeSearchOrder = nextOrder);
    _jumpToMessageId(_searchMatchIds[nextOrder], messages);
  }

  void _jumpToMessageId(String messageId, List<ChatMessage> messages) {
    if (!_chatScrollController.hasClients || messages.isEmpty) return;
    final idx = messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return;
    final maxScroll = _chatScrollController.position.maxScrollExtent;
    final ratio = messages.length <= 1
        ? 0.0
        : (messages.length - 1 - idx) / (messages.length - 1);
    final targetOffset = (maxScroll * ratio).clamp(0.0, maxScroll);
    _chatScrollController.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void initState() {
    super.initState();
    _voiceCtrl = ref.read(characterVoiceProvider.notifier);
    _chatScrollController.addListener(_onChatScroll);
    desktopLiveDragResizingNotifier.addListener(_handleLiveDragEnd);
    desktopEscapeInterceptor = _handleStageEscape;
    unawaited(_loadBookmarks());
  }

  @override
  void didUpdateWidget(covariant DesktopChatStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.character.id != widget.character.id) {
      _closeSearchBar();
      unawaited(_loadBookmarks());
    }
  }

  @override
  void dispose() {
    if (identical(desktopEscapeInterceptor, _handleStageEscape)) {
      desktopEscapeInterceptor = null;
    }
    _chatScrollController.removeListener(_onChatScroll);
    _chatScrollController.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    desktopLiveDragResizingNotifier.removeListener(_handleLiveDragEnd);
    _wingAnimTimer?.cancel();
    _inspectorAnimTimer?.cancel();
    _pointerParallaxNotifier.dispose();
    _voiceCtrl?.stopOnLeaveRoom();
    super.dispose();
  }

  void _toggleCrystalBackdropMode() {
    HapticFeedback.selectionClick();
    setState(() => _crystalBackdropMode = !_crystalBackdropMode);
  }

  void _toggleCinemaFocusMode() {
    HapticFeedback.selectionClick();
    _triggerWingAnimation();
    _triggerInspectorAnimation();
    setState(() {
      _purePortraitShowcase = false;
      _cinemaFocusMode = !_cinemaFocusMode;
      if (_cinemaFocusMode) {
        _showPortraitWing = true;
        _manualInspectorOpen = false;
        _customPortraitWingWidth = null;
      }
    });
  }

  void _togglePurePortraitShowcase() {
    HapticFeedback.selectionClick();
    setState(() {
      _purePortraitShowcase = !_purePortraitShowcase;
    });
  }

  void _exitPurePortraitIfActive() {
    if (_purePortraitShowcase) {
      HapticFeedback.selectionClick();
      setState(() => _purePortraitShowcase = false);
    }
  }

  void _openThemeWorkshop(UiPreferences prefs) {
    HapticFeedback.selectionClick();
    final notifier = ref.read(uiPreferencesProvider.notifier);
    showDesktopThemePaletteDialog(
      context,
      currentPreset: prefs.preset,
      onSelectPreset: notifier.setPreset,
      currentEffectLevel: prefs.effectLevel,
      onSelectEffectLevel: notifier.setEffectLevel,
    );
  }

  CharacterStatusData? _findLatestStatus(List<ChatMessage> messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      final st = messages[i].statusData;
      if (st != null) return st;
    }
    return null;
  }

  Future<void> _handleImportDynamicPortrait(CharacterCardModel activeChar) async {
    if (activeChar.isCustom) {
      final imported = await showPortraitImportSheet(
        context,
        initialUrl: activeChar.portraitAssetOrUrl,
        initialType: activeChar.effectivePortraitType,
        initialMeta: activeChar.portraitMeta,
        title: '为「${activeChar.name}」导入动态立绘 / Live2D',
      );
      if (imported == null || !mounted) return;
      try {
        await ref.read(characterListProvider.notifier).updateCharacterPortrait(
              activeChar.id,
              portraitUrl: imported.portraitUrl,
              portraitType: imported.portraitType,
              portraitMeta: imported.portraitMeta,
            );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已更新「${activeChar.name}」的动态立绘')),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存立绘失败：$e')),
        );
      }
    } else {
      await showCustomBackgroundSheet(
        context,
        characterId: activeChar.id,
        characterName: activeChar.name,
        initialScope: CustomBackgroundScope.characterChat,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeChar = widget.character;
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final desktopPrefs = ref.watch(desktopWorkspacePrefsProvider);
    final desktopPrefsCtrl = ref.read(desktopWorkspacePrefsProvider.notifier);
    final currentUser = ref.watch(authControllerProvider).user;
    final stardustDensity = switch (desktopPrefs.fxProfile) {
      DesktopFxProfile.cinematic => 26,
      DesktopFxProfile.balanced => 12,
      DesktopFxProfile.calm => 0,
    };
    final allCharacters = ref.watch(characterListProvider);
    final session = ref.watch(chatSessionProvider(activeChar.id));
    final controller = ref.read(chatSessionProvider(activeChar.id).notifier);
    final voiceState = ref.watch(characterVoiceProvider);
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);

    // 监听新剧情回复完成：若玩家开启「自动朗读」，自动提取台词与情绪深情念出
    ref.listen<ChatSessionState>(chatSessionProvider(activeChar.id),
        (prev, next) {
      if (prev?.isGenerating == true && !next.isGenerating) {
        final msgs = next.messages;
        if (msgs.isNotEmpty &&
            msgs.last.role == MessageRole.assistant &&
            !msgs.last.isStreaming &&
            msgs.last.content.trim().isNotEmpty) {
          voiceCtrl.autoSpeakIfEnabled(
            messageId: msgs.last.id,
            rawText: msgs.last.content,
            character: activeChar,
          );
        }
      }
    });
    ref.listen<CharacterVoicePlaybackState>(characterVoiceProvider,
        (prev, next) {
      if (next.lastError.isNotEmpty && next.lastError != prev?.lastError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(next.lastError)),
        );
      }
    });

    final messages = session.messages;
    final latestAssistantId =
        messages.isNotEmpty && messages.last.role == MessageRole.assistant
            ? messages.last.id
            : null;
    final latestStatus = _findLatestStatus(messages);
    final size = MediaQuery.sizeOf(context);
    final screenW = size.width;
    final isCompactDesktop = isCompactDesktopLayout(context);
    // 960~1179px（及 Windows 窄窗 760~1179px）下右侧控制面板走悬浮侧滑抽屉，避免左中右三栏硬挤把中枢压扁
    final useDrawerInspector = isCompactDesktop;
    if (_autoInspectorVisible == null) {
      _autoInspectorVisible = screenW >= kUltraWideDesktopBreakpoint;
    } else if (screenW >= kUltraWideDesktopBreakpoint) {
      _autoInspectorVisible = true;
    } else if (screenW < kUltraWideDesktopBreakpoint - 40.0) {
      _autoInspectorVisible = false;
    }
    final showInspector = (_cinemaFocusMode || useDrawerInspector)
        ? false
        : (_manualInspectorOpen ?? _autoInspectorVisible!);

    final stagePad = isCompactDesktop ? 10.0 : 14.0;
    const double minCentralWidth = 560.0;
    final double inspectorWidth = showInspector ? 330.0 : 0.0;
    final double availableForWingAndCenter =
        screenW - stagePad * 2 - inspectorWidth - 16.0;
    final double minWingWidth =
        (screenW * 0.22).clamp(220.0, isCompactDesktop ? 248.0 : 272.0);
    final double defaultWingWidth = _cinemaFocusMode
        ? (screenW * 0.34).clamp(300.0, 480.0)
        : (isCompactDesktop
            ? (screenW * 0.25).clamp(220.0, 288.0)
            : (screenW * 0.265).clamp(268.0, 360.0));
    final double maxAllowedWingWidth = (_cinemaFocusMode
            ? (screenW * 0.36).clamp(320.0, 520.0)
            : (screenW * 0.32).clamp(280.0, 440.0))
        .clamp(minWingWidth, math.max(minWingWidth, availableForWingAndCenter - minCentralWidth));
    final double portraitWingWidth = (_customPortraitWingWidth ?? defaultWingWidth)
        .clamp(minWingWidth, maxAllowedWingWidth);
    // 若扣除侧栏后中枢阅读宽度不足 560px，自动收起左翼立绘防挤压
    final bool effectiveShowPortraitWing = _showPortraitWing &&
        (availableForWingAndCenter - portraitWingWidth) >= minCentralWidth;

    // 桌面端大背景智能解析优先级（实现 1+3 双比例一键自动联动）：
    // 1. 当前角色专属手动设置的剧场背景（若选的是官方竖版动态立绘，自动切换为 16:9 横版大背景）
    // 2. 当前角色配对的 16:9 横版大背景立绘（官方「星海圣咏」或玩家上传绑定的横版大背景）
    // 3. 全局自定义聊天背景 -> 4. 当前主题宽屏壁纸
    final charSpecificBg = prefs.chatBackgroundByCharacter[activeChar.id]?.trim();
    final pairedWideBg = activeChar.desktopWideBackdropSource;
    final pairedWideMeta = activeChar.desktopWideBackdropMeta;
    final globalChatBg = prefs.customChatBackgroundUrl?.trim();

    String? resolvedBackdropUrl;
    PortraitMediaMeta? resolvedBackdropMeta;
    bool backdropLinkedFromCharacter = false;

    if (charSpecificBg != null && charSpecificBg.isNotEmpty) {
      final upgraded = inferPairedWideMediaUrl(charSpecificBg);
      if (upgraded != null) {
        resolvedBackdropUrl = upgraded;
        resolvedBackdropMeta = PortraitMediaMeta(
          mediaUrl: upgraded,
          posterUrl: inferPairedWidePosterUrl(upgraded) ?? '',
          format: PortraitMediaTypeExt.inferFormatFromUrl(upgraded),
          loop: true,
          muted: true,
        );
      } else {
        resolvedBackdropUrl = charSpecificBg;
        final rawMeta = prefs.backgroundMetaByKey['char:${activeChar.id}'];
        resolvedBackdropMeta = rawMeta != null && rawMeta.isNotEmpty
            ? PortraitMediaMeta.fromJson(rawMeta)
            : PortraitMediaMeta(mediaUrl: charSpecificBg);
      }
    } else if (pairedWideBg != null && pairedWideBg.isNotEmpty) {
      resolvedBackdropUrl = pairedWideBg;
      resolvedBackdropMeta = pairedWideMeta;
      backdropLinkedFromCharacter = true;
    } else if (globalChatBg != null && globalChatBg.isNotEmpty) {
      final upgraded = inferPairedWideMediaUrl(globalChatBg);
      resolvedBackdropUrl = upgraded ?? globalChatBg;
      final rawMeta = prefs.backgroundMetaByKey['chat'];
      resolvedBackdropMeta = upgraded != null
          ? PortraitMediaMeta(
              mediaUrl: upgraded,
              posterUrl: inferPairedWidePosterUrl(upgraded) ?? '',
              format: PortraitMediaTypeExt.inferFormatFromUrl(upgraded),
              loop: true,
              muted: true,
            )
          : (rawMeta != null && rawMeta.isNotEmpty
              ? PortraitMediaMeta.fromJson(rawMeta)
              : PortraitMediaMeta(mediaUrl: globalChatBg));
    }

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSearchBar,
        const SingleActivator(LogicalKeyboardKey.keyF, alt: true):
            _toggleCinemaFocusMode,
        const SingleActivator(LogicalKeyboardKey.keyP, alt: true): () =>
            _openThemeWorkshop(prefs),
        const SingleActivator(LogicalKeyboardKey.keyH, alt: true):
            _togglePurePortraitShowcase,
        const SingleActivator(LogicalKeyboardKey.keyT, alt: true):
            _toggleCrystalBackdropMode,
        if (_showSearchBar)
          const SingleActivator(LogicalKeyboardKey.escape): _closeSearchBar
        else if (_purePortraitShowcase)
          const SingleActivator(LogicalKeyboardKey.escape):
              _exitPurePortraitIfActive,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: tokens.scaffoldBg,
        endDrawer: useDrawerInspector
            ? SessionControlDrawer(
                character: activeChar,
                live2dController: widget.live2dController,
              )
            : null,
        body: KeyedSubtree(
          key: const Key('desktop_chat_stage'),
          child: DesktopCursorAuraOverlay(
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
                    if ((nx - prev.dx).abs() > 0.035 ||
                        (ny - prev.dy).abs() > 0.035) {
                      // 局部通知视差更新，绝不触发整个聊天舞台全树 rebuild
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
                // 1. 全屏剧场氛围环境背景（双比例横版自动联动 + 溶图转场 + 呼吸极光 + 鼠标 3D 视差 + 清透光幕）
                ValueListenableBuilder<Offset>(
                  valueListenable: _pointerParallaxNotifier,
                  builder: (context, parallax, _) =>
                      _DesktopChatEnvironmentBackdrop(
                    key: const Key('desktop_chat_backdrop'),
                    preset: prefs.preset,
                    character: activeChar,
                    resolvedBackdropUrl: resolvedBackdropUrl,
                    resolvedBackdropMeta: resolvedBackdropMeta,
                    dimOpacity:
                        _purePortraitShowcase ? 0.04 : prefs.backdropDim,
                    crystalMode: _crystalBackdropMode || _purePortraitShowcase,
                    effectLevel: prefs.effectLevel,
                    enableBreathing: prefs.portraitBreathing,
                    parallax: parallax,
                  ),
                ),

                // 1.5 Windows 原生桌面端专属 GPU 三层景深星尘视差舞台（仅在主题无自带粒子时启用）
                if (isWindowsDesktopApp &&
                    stardustDensity > 0 &&
                    (prefs.preset.ambientEffect ==
                            ThemeAmbientEffectType.none ||
                        prefs.effectLevel == AmbientEffectLevel.minimal))
                  ValueListenableBuilder<Offset>(
                    valueListenable: _pointerParallaxNotifier,
                    builder: (context, parallax, _) =>
                        DesktopAmbientStardustStage(
                      primaryColor: activeChar.accentColor,
                      secondaryColor: tokens.secondaryAccent,
                      isDark: tokens.isDark,
                      parallax: parallax,
                      density: stardustDensity,
                    ),
                  ),

                // 2. 桌面独占「纯享立绘写真模式」或「三栏 Galgame 电影级清透剧场布局」
                if (_purePortraitShowcase)
                  SafeArea(
                    child: _DesktopPurePortraitShowcase(
                      key: const Key('desktop_pure_portrait_showcase'),
                      character: activeChar,
                      latestStatus: latestStatus,
                      isGenerating: session.isGenerating,
                      enableBreathing: prefs.portraitBreathing,
                      hasWideBackdrop: backdropLinkedFromCharacter ||
                          (resolvedBackdropUrl != null &&
                              resolvedBackdropUrl.isNotEmpty) ||
                          prefs.preset == TavernThemePreset.starlightOracle ||
                          prefs.preset == TavernThemePreset.astralNeko,
                      live2dController: widget.live2dController,
                      onImportPortrait: () =>
                          _handleImportDynamicPortrait(activeChar),
                      onOpenThemeWorkshop: () => _openThemeWorkshop(prefs),
                      onExitShowcase: _togglePurePortraitShowcase,
                    ),
                  )
                else
                SafeArea(
                  child: Padding(
                    padding: EdgeInsets.all(stagePad),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 左翼：角色正常 9:16 竖版动态立绘专属舞台（支持可拖拽自由调宽，窗口缩放 1:1 零滞后跟手，
                        // 仅在显式点击展开/收起/巨幕切换时启用丝滑缓动；拖边临时穿越阈值时同一 Element 离屏保活 MP4 避免重建闪烁）
                        if (effectiveShowPortraitWing ||
                            (_showPortraitWing &&
                                desktopLiveDragResizingNotifier.value)) ...[
                          Offstage(
                            offstage: !effectiveShowPortraitWing,
                            child: TickerMode(
                              enabled: effectiveShowPortraitWing,
                              child: RepaintBoundary(
                                child: AnimatedContainer(
                                  duration: (_animateWingTransition &&
                                          _customPortraitWingWidth == null &&
                                          !desktopResizingNotifier.value)
                                      ? const Duration(milliseconds: 240)
                                      : Duration.zero,
                                  curve: Curves.easeOutCubic,
                                  width: portraitWingWidth,
                                  child: _DesktopPortraitTheaterWing(
                                    character: activeChar,
                                    allCharacters: allCharacters,
                                    latestStatus: latestStatus,
                                    isGenerating: session.isGenerating,
                                    enableBreathing: prefs.portraitBreathing,
                                    cinemaFocusMode: _cinemaFocusMode,
                                    dualBackdropActive:
                                        backdropLinkedFromCharacter,
                                    live2dController: widget.live2dController,
                                    onBackHome: () {
                                      if (context.canPop()) {
                                        context.pop();
                                      } else {
                                        context.go('/');
                                      }
                                    },
                                    onSwitchCharacter: (nextId) {
                                      if (nextId != activeChar.id) {
                                        context.go('/chat/$nextId');
                                      }
                                    },
                                    onImportPortrait: () =>
                                        _handleImportDynamicPortrait(
                                      activeChar,
                                    ),
                                    onCustomBackground: () =>
                                        showCustomBackgroundSheet(
                                      context,
                                      characterId: activeChar.id,
                                      characterName: activeChar.name,
                                      initialScope:
                                          CustomBackgroundScope.characterChat,
                                    ),
                                    voiceLabel: VoicePresetOption.byId(
                                      activeChar
                                          .effectiveVoiceConfig.voicePresetId,
                                    ).label,
                                    autoSpeakEnabled:
                                        voiceState.autoSpeakReplies,
                                    isVoiceSpeaking: voiceState.isPlaying &&
                                        voiceState.activeCharacterId ==
                                            activeChar.id,
                                    activeVoiceEmotion:
                                        voiceState.activeCharacterId ==
                                                activeChar.id
                                            ? voiceState.emotionLabel
                                            : '',
                                    onOpenVoiceStudio: () =>
                                        showCharacterVoiceStudioSheet(
                                      context,
                                      ref,
                                      character: activeChar,
                                    ),
                                    onCollapseWing: () {
                                      HapticFeedback.selectionClick();
                                      _triggerWingAnimation();
                                      setState(() {
                                        _cinemaFocusMode = false;
                                        _showPortraitWing = false;
                                      });
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (effectiveShowPortraitWing)
                            DesktopResizableSplitHandle(
                              key: const Key('desktop_chat_split_handle'),
                              accentColor: activeChar.accentColor,
                              secondaryColor: tokens.secondaryAccent,
                              onDragDelta: (dx) {
                                _animateWingTransition = false;
                                setState(() {
                                  final base = _customPortraitWingWidth ??
                                      portraitWingWidth;
                                  _customPortraitWingWidth = (base + dx)
                                      .clamp(minWingWidth, maxAllowedWingWidth);
                                });
                              },
                              onDoubleTapReset: () {
                                HapticFeedback.selectionClick();
                                _triggerWingAnimation();
                                setState(() => _customPortraitWingWidth = null);
                              },
                            ),
                        ],

                        // 中枢：黄金阅读宽度（maxWidth 820px）水晶清透剧场主舞台，与底部输入栏严格共轴
                        Expanded(
                          child: Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: _cinemaFocusMode ? 860 : 820,
                              ),
                              child: DesktopPrismaticRim(
                                primaryColor: activeChar.accentColor,
                                secondaryColor: tokens.secondaryAccent,
                                activeGlow: session.isGenerating,
                                borderRadius: BorderRadius.circular(24),
                                child: GlassSurface(
                                  blur: _crystalBackdropMode
                                      ? (prefs.glassBlur * 0.45)
                                          .clamp(3.0, 10.0)
                                      : (prefs.glassBlur + 2).clamp(10.0, 20.0),
                                  color: tokens.surfaceElevated
                                      .withOpacityCompat(
                                    _crystalBackdropMode
                                        ? (tokens.isDark ? 0.44 : 0.56)
                                        : (tokens.isDark ? 0.72 : 0.82),
                                  ),
                                  borderColor: activeChar.accentColor
                                      .withOpacityCompat(
                                    _crystalBackdropMode
                                        ? (tokens.isDark ? 0.36 : 0.30)
                                        : (tokens.isDark ? 0.30 : 0.25),
                                  ),
                                  borderRadius: BorderRadius.circular(24),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withOpacityCompat(
                                        tokens.isDark ? 0.28 : 0.08,
                                      ),
                                      blurRadius: 26,
                                      offset: const Offset(0, 10),
                                    ),
                                  ],
                                  child: Column(
                                    children: [
                                      if (isWindowsDesktopApp)
                                        DesktopAuroraBorderLine(
                                          primaryColor: activeChar.accentColor,
                                          secondaryColor:
                                              tokens.secondaryAccent,
                                          height: 1.5,
                                          opacity: 0.85,
                                        ),
                                      // 中枢剧场顶栏
                                      _DesktopChatHeaderBar(
                                        character: activeChar,
                                        session: session,
                                        prefs: prefs,
                                        showPortraitWing:
                                            effectiveShowPortraitWing,
                                        showInspector: showInspector,
                                        cinemaFocusMode: _cinemaFocusMode,
                                        crystalBackdropMode:
                                            _crystalBackdropMode,
                                        isPinned: desktopPrefs
                                            .isPinned(activeChar.id),
                                        onTogglePin: isWindowsDesktopApp
                                            ? () => desktopPrefsCtrl
                                                .togglePinCharacter(
                                                    activeChar.id)
                                            : null,
                                        onBackHome: () {
                                          if (context.canPop()) {
                                            context.pop();
                                          } else {
                                            context.go('/');
                                          }
                                        },
                                        onTogglePortraitWing: () {
                                          HapticFeedback.selectionClick();
                                          _triggerWingAnimation();
                                          setState(() {
                                            _cinemaFocusMode = false;
                                            _showPortraitWing =
                                                !_showPortraitWing;
                                          });
                                        },
                                        onToggleCrystalMode:
                                            _toggleCrystalBackdropMode,
                                        onToggleCinemaFocus:
                                            _toggleCinemaFocusMode,
                                        onTogglePureShowcase:
                                            _togglePurePortraitShowcase,
                                        onOpenThemeWorkshop: () =>
                                            _openThemeWorkshop(prefs),
                                        onSwitchModel: () =>
                                            showModelSwitcherSheet(
                                          context,
                                          ref,
                                          characterId: activeChar.id,
                                          currentModel: session.activeModelName,
                                          saveImmediately: true,
                                        ),
                                        onToggleReadingMode: () {
                                          final next = prefs.readingMode ==
                                                  ReadingMode.immersive
                                              ? ReadingMode.bubble
                                              : ReadingMode.immersive;
                                          ref
                                              .read(
                                                uiPreferencesProvider.notifier,
                                              )
                                              .setReadingMode(next);
                                        },
                                        bookmarkCount: _bookmarkedIds.length,
                                        onSearchChat: _openSearchBar,
                                        onOpenBookmarks: () =>
                                            showChatBookmarksDialog(
                                          context: context,
                                          characterName: activeChar.name,
                                          userName:
                                              currentUser?.nickname ?? '旅人',
                                          messages: messages,
                                          bookmarkedIds: _bookmarkedIds,
                                          onJumpToMessage: (id) =>
                                              _jumpToMessageId(id, messages),
                                          onRemoveBookmark: _toggleBookmark,
                                        ),
                                        onOpenCheckpoints: () =>
                                            showChatCheckpointsDialog(
                                          context: context,
                                          characterName: activeChar.name,
                                          controller: controller,
                                        ),
                                        onExportNovel: () =>
                                            showChatNovelExportDialog(
                                          context: context,
                                          characterName: activeChar.name,
                                          userName:
                                              currentUser?.nickname ?? '旅人',
                                          messages: messages,
                                        ),
                                        onExportPngCard: () async {
                                          try {
                                            final saved =
                                                await CharacterCardPngExporter
                                                    .exportCharacterCardPng(
                                              activeChar,
                                            );
                                            if (mounted && saved != null) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    '已导出标准 PNG 角色卡：$saved',
                                                  ),
                                                ),
                                              );
                                            }
                                          } catch (e) {
                                            if (mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                SnackBar(
                                                  content: Text('导出角色卡失败：$e'),
                                                ),
                                              );
                                            }
                                          }
                                        },
                                          onToggleInspector: () {
                                          HapticFeedback.selectionClick();
                                          if (useDrawerInspector) {
                                            _scaffoldKey.currentState
                                                ?.openEndDrawer();
                                            return;
                                          }
                                          _triggerInspectorAnimation();
                                          setState(() {
                                            _cinemaFocusMode = false;
                                            _manualInspectorOpen =
                                                !showInspector;
                                          });
                                        },
                                      ),

                              // 桌面端「最近活跃旅伴」速切胶囊条（不退回大厅即可在多位旅伴间丝滑跳切）
                              if (allCharacters.length > 1)
                                _DesktopRecentCompanionsStrip(
                                  activeCharacterId: activeChar.id,
                                  allCharacters: allCharacters,
                                  recentIds: desktopPrefs.recentCharacterIds,
                                  pinnedIds: desktopPrefs.pinnedCharacterIds,
                                  onSelectCharacter: (id) {
                                    if (id == activeChar.id) return;
                                    desktopPrefsCtrl.recordRecentCharacter(id);
                                    context.go('/chat/$id');
                                  },
                                ),

                              // 阶段 C：剧情全文搜索栏（Ctrl+F 唤起，实时高亮与楼层跳转）
                              if (_showSearchBar)
                                ChatInlineSearchBar(
                                  controller: _searchCtrl,
                                  focusNode: _searchFocus,
                                  matchCount: _searchMatchIds.length,
                                  activeMatchOrder: _activeSearchOrder,
                                  accentColor: activeChar.accentColor,
                                  onChanged: (q) =>
                                      _updateSearchMatches(q, messages),
                                  onPrev: () => _stepSearchMatch(-1, messages),
                                  onNext: () => _stepSearchMatch(1, messages),
                                  onClose: _closeSearchBar,
                                ),

                              Divider(
                                height: 1,
                                color: tokens.glassBorder,
                              ),

                              // 中部对话流（100% 共享 ChatMessageItem 与全部操作能力，隔离 RepaintBoundary 防侧栏动画连带重绘）
                              Expanded(
                                child: RepaintBoundary(
                                  child: Stack(
                                    children: [
                                      GestureDetector(
                                        onTap: () =>
                                            FocusScope.of(context).unfocus(),
                                        child: ListView.builder(
                                          controller: _chatScrollController,
                                          reverse: true,
                                    addAutomaticKeepAlives: false,
                                    physics: const BouncingScrollPhysics(),
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      14,
                                      10,
                                      14,
                                    ),
                                    itemCount: messages.length +
                                        (session.hasMoreHistory ? 1 : 0),
                                    itemBuilder: (context, reversedIndex) {
                                      if (session.hasMoreHistory &&
                                          reversedIndex == messages.length) {
                                        return Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            16,
                                            6,
                                            16,
                                            12,
                                          ),
                                          child: Center(
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              onTap: session.isLoadingMore
                                                  ? null
                                                  : controller
                                                      .loadOlderMessages,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 14,
                                                  vertical: 7,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: tokens.surfaceElevated
                                                      .withOpacityCompat(0.90),
                                                  borderRadius:
                                                      BorderRadius.circular(999),
                                                  border: Border.all(
                                                    color: tokens.glassBorder,
                                                  ),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    if (session
                                                        .isLoadingMore) ...[
                                                      SizedBox(
                                                        width: 12,
                                                        height: 12,
                                                        child:
                                                            CircularProgressIndicator(
                                                          strokeWidth: 1.8,
                                                          color: activeChar
                                                              .accentColor,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 7),
                                                      Text(
                                                        '正在加载更早记录…',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          color: tokens
                                                              .secondaryText,
                                                        ),
                                                      ),
                                                    ] else ...[
                                                      Icon(
                                                        Icons.history_rounded,
                                                        size: 14,
                                                        color: activeChar
                                                            .accentColor,
                                                      ),
                                                      const SizedBox(width: 5),
                                                      Text(
                                                        '加载更早的对话记录',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: tokens
                                                              .primaryText,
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
                                      final msgIndex =
                                          messages.length - 1 - reversedIndex;
                                      final msg = messages[msgIndex];
                                      final activePortraitType =
                                          activeChar.effectivePortraitType;
                                      var allowDynamicAvatar = true;
                                      if (msg.role == MessageRole.assistant &&
                                          activePortraitType ==
                                              PortraitMediaType.live2d) {
                                        allowDynamicAvatar =
                                            msg.id == latestAssistantId;
                                      }
                                      return ChatMessageItem(
                                        key: ValueKey(msg.id),
                                        message: msg,
                                        isGenerating: session.isGenerating,
                                        characterName: activeChar.name,
                                        characterPortrait:
                                            activeChar.avatarMediaSource,
                                        characterPortraitType:
                                            activePortraitType,
                                        characterPortraitMeta:
                                            activeChar.portraitMeta,
                                        enableDynamicCharacterAvatar:
                                            allowDynamicAvatar,
                                        userName: currentUser?.nickname,
                                        userAvatar: currentUser?.avatarUrl,
                                        accentColor: activeChar.accentColor,
                                        isLatestAssistant:
                                            msg.id == latestAssistantId,
                                        prefs: prefs,
                                        onSwipeBranch: (delta) =>
                                            controller.swipeBranch(
                                          msg.id,
                                          delta,
                                        ),
                                        onRegenerate: controller
                                            .regenerateLastAssistantMessage,
                                        onEdit: (newText) =>
                                            controller.editMessage(
                                          msg.id,
                                          newText,
                                        ),
                                        onDelete: () =>
                                            controller.deleteMessage(msg.id),
                                        onPlayVoice: msg.role ==
                                                MessageRole.assistant
                                            ? () => voiceCtrl.toggleSpeakMessage(
                                                  messageId: msg.id,
                                                  rawText: msg.content,
                                                  character: activeChar,
                                                )
                                            : null,
                                        isVoiceLoading: voiceState
                                            .isSynthesizingMessage(msg.id),
                                        isVoicePlaying: voiceState
                                            .isPlayingMessage(msg.id),
                                        voiceEmotionLabel: voiceState
                                                .isPlayingMessage(msg.id)
                                            ? voiceState.emotionLabel
                                            : '',
                                        streamingPatchListenable: msg.isStreaming
                                            ? controller.streamingPatchNotifier
                                            : null,
                                        isBookmarked:
                                            _bookmarkedIds.contains(msg.id),
                                        onToggleBookmark: () =>
                                            _toggleBookmark(msg.id),
                                        onCreateCheckpoint: () =>
                                            showChatCheckpointsDialog(
                                          context: context,
                                          characterName: activeChar.name,
                                          controller: controller,
                                          prefillUpToMessageId: msg.id,
                                          prefillFloor: msgIndex + 1,
                                        ),
                                        isSearchHighlighted:
                                            _searchMatchIds.isNotEmpty &&
                                                _activeSearchOrder <
                                                    _searchMatchIds.length &&
                                                _searchMatchIds[
                                                        _activeSearchOrder] ==
                                                    msg.id,
                                      );
                                    },
                                  ),
                                ),
                                      if (_showScrollToBottom)
                                        Positioned(
                                          right: 18,
                                          bottom: 16,
                                          child: Material(
                                            color: tokens.surfaceElevated
                                                .withOpacityCompat(0.94),
                                            elevation: 4,
                                            shadowColor: Colors.black
                                                .withOpacityCompat(0.24),
                                            shape: StadiumBorder(
                                              side: BorderSide(
                                                color: activeChar.accentColor
                                                    .withOpacityCompat(0.45),
                                              ),
                                            ),
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              onTap: _scrollToBottom,
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 13,
                                                  vertical: 8,
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      session.isGenerating
                                                          ? Icons
                                                              .auto_awesome_rounded
                                                          : Icons.south_rounded,
                                                      size: 15,
                                                      color: activeChar
                                                          .accentColor,
                                                    ),
                                                    const SizedBox(width: 6),
                                                    Text(
                                                      session.isGenerating
                                                          ? '正在生成，回到底部'
                                                          : '回到底部',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color:
                                                            tokens.primaryText,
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

                              if (session.streamError != null &&
                                  session.streamError!.trim().isNotEmpty)
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(12, 0, 12, 6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: tokens.surfaceElevated
                                          .withOpacityCompat(0.94),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: activeChar.accentColor
                                            .withOpacityCompat(0.45),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.wifi_off_rounded,
                                          size: 16,
                                          color: activeChar.accentColor,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            session.streamError!,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: tokens.primaryText,
                                            ),
                                          ),
                                        ),
                                        TextButton(
                                          key: const Key('chat_stream_retry_btn'),
                                          style: TextButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                          ),
                                          onPressed: session.isGenerating
                                              ? null
                                              : (session.retry?.run ??
                                                  controller
                                                      .regenerateLastAssistantMessage),
                                          child: Text(
                                            session.retry?.label ?? '重新生成',
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: '关闭提示',
                                          visualDensity: VisualDensity.compact,
                                          constraints:
                                              const BoxConstraints.tightFor(
                                            width: 30,
                                            height: 30,
                                          ),
                                          padding: EdgeInsets.zero,
                                          onPressed:
                                              controller.clearStreamError,
                                          icon: Icon(
                                            Icons.close_rounded,
                                            size: 16,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                              // 底部创作输入台（支持 Enter 发送 / Shift+Enter 换行 + 按角色草稿持久化 + 语音）
                              ChatInputBar(
                                draftKey: '${currentUser?.id ?? 'guest'}::${activeChar.id}',
                                isGenerating: session.isGenerating,
                                accentColor: activeChar.accentColor,
                                blur: prefs.glassBlur,
                                onSend: (text) {
                                  controller.sendUserMessage(text);
                                  WidgetsBinding.instance.addPostFrameCallback(
                                    (_) => _scrollToBottom(),
                                  );
                                },
                                onSendVoice: (sec, path) {
                                  controller.sendVoiceMessage(
                                    durationSec: sec,
                                    filePath: path,
                                  );
                                  WidgetsBinding.instance.addPostFrameCallback(
                                    (_) => _scrollToBottom(),
                                  );
                                },
                                onStop: controller.stopGeneration,
                              ),
                            ],
                          ),
                        ),
                        ),
                      ),
                    ),
                  ),

                  // 右翼：常驻可折叠会话与世界书控制台（显式开关丝滑滑入滑出，窗口拖拽缩放 1:1 零滞后）
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: showInspector ? 1.0 : 0.0),
                    duration: (_animateInspectorTransition &&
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
                        padding: const EdgeInsets.only(left: 14),
                        child: SizedBox(
                          width: 306,
                          child: DesktopPrismaticRim(
                            primaryColor: tokens.accent,
                            secondaryColor: tokens.secondaryAccent,
                            borderRadius: BorderRadius.circular(24),
                            child: SessionControlDrawer(
                              character: activeChar,
                              live2dController: widget.live2dController,
                              embedded: true,
                              crystalTranslucent: _crystalBackdropMode,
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
    ),
    ),
    );
  }
}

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

    // 清透琉璃态下大幅削减全屏暗色遮罩，彻底释放 16:9 横版大立绘的通透色彩与细节
    final overlayBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
    final alphaTop = crystalMode
        ? (dimOpacity * 0.42).clamp(0.03, 0.46)
        : (tokens.isDark
            ? (dimOpacity + 0.06).clamp(0.22, 0.80)
            : (dimOpacity + 0.12).clamp(0.28, 0.84));
    final alphaBottom = crystalMode
        ? (dimOpacity * 0.72).clamp(0.06, 0.58)
        : (tokens.isDark
            ? (dimOpacity + 0.10).clamp(0.28, 0.86)
            : (dimOpacity + 0.16).clamp(0.34, 0.88));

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
        if (preset.ambientEffect != ThemeAmbientEffectType.none &&
            effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: preset.ambientEffect,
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
                    child: portrait,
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
                  PopupMenuButton<String>(
                    tooltip: '切换同书架其他角色',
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
          Positioned(
            left: 14,
            right: 14,
            bottom: 14,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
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
                          color: character.accentColor.withOpacityCompat(0.90),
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
                              tokens.secondaryAccent.withOpacityCompat(0.85),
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
                            color: character.accentColor.withOpacityCompat(0.65),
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
                const SizedBox(height: 6),
                Text(
                  character.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    letterSpacing: 0.4,
                    shadows: [
                      Shadow(blurRadius: 12, color: Color(0xCC000000)),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  character.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.6,
                    fontWeight: FontWeight.w500,
                    color: Color.lerp(character.accentColor, Colors.white, 0.52),
                  ),
                ),
                const SizedBox(height: 10),
                // 实时状态胶囊（好感度 + 地点 + 心境，桌面端清晰舒展排版）
                Container(
                  padding: const EdgeInsets.all(11),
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
                      Row(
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
                                color: Colors.white.withOpacityCompat(0.16),
                                alignment: Alignment.centerLeft,
                                child: FractionallySizedBox(
                                  widthFactor: (affinity / 100.0).clamp(0.0, 1.0),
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
                      const SizedBox(height: 7),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1.5),
                            child: Icon(
                              Icons.location_on_outlined,
                              size: 14,
                              color: Colors.white.withOpacityCompat(0.82),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              mood.isNotEmpty ? '$location · $mood' : location,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.6,
                                height: 1.38,
                                color: Colors.white.withOpacityCompat(0.90),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 9),
                // 快捷立绘与背景切换按钮
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: Colors.black.withOpacityCompat(0.42),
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
                          backgroundColor: Colors.black.withOpacityCompat(0.42),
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
                          ? character.accentColor.withOpacityCompat(0.28)
                          : Colors.black.withOpacityCompat(0.46),
                      side: BorderSide(
                        color: widget.isVoiceSpeaking || widget.autoSpeakEnabled
                            ? character.accentColor.withOpacityCompat(0.75)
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
                                ? character.accentColor.withOpacityCompat(0.86)
                                : Colors.white.withOpacityCompat(0.16),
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

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: LayoutBuilder(
        builder: (context, headerBox) {
          final barW = headerBox.maxWidth;
          final compactPills = barW < 640;
          final ultraCompact = barW < 520;
          final modelMaxW =
              ultraCompact ? 96.0 : (compactPills ? 128.0 : 176.0);

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (!showPortraitWing) ...[
                IconButton(
                  tooltip: '返回酒馆大厅',
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 30, height: 30),
                  padding: EdgeInsets.zero,
                  onPressed: onBackHome,
                  icon: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 16,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Tooltip(
                message: showPortraitWing ? '收起左侧立绘舞台' : '展开左侧立绘舞台',
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: onTogglePortraitWing,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 30,
                      height: 30,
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
                        size: const Size(15, 15),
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
                        width: 30,
                        height: 30,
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
                          size: 16,
                          color: isPinned
                              ? const Color(0xFFF59E0B)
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
                    const SizedBox(height: 1.5),
                    Text(
                      session.isGenerating
                          ? '正在为你编织下一段剧情…'
                          : (compactPills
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
                ),
              ),
              const SizedBox(width: 6),
              // 模型切换胶囊（与右侧 4 枚微光胶囊严格 30px 等高齐平，平板横屏下自动限宽）
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: onSwitchModel,
                  child: Container(
                    height: 32,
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
              PopupMenuButton<String>(
                key: const Key('desktop_rp_tools_menu_btn'),
                tooltip: '深度 RP 工具箱（搜索 / 金句书签 / 剧情存档 / 导出电子书）',
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                onSelected: (v) {
                  switch (v) {
                    case 'search':
                      onSearchChat();
                      break;
                    case 'bookmarks':
                      onOpenBookmarks();
                      break;
                    case 'checkpoints':
                      onOpenCheckpoints();
                      break;
                    case 'export_novel':
                      onExportNovel();
                      break;
                    case 'export_png':
                      onExportPngCard();
                      break;
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem<String>(
                    value: 'search',
                    child: Row(
                      children: [
                        Icon(Icons.search_rounded, size: 17),
                        SizedBox(width: 8),
                        Text('搜剧情关键词 (Ctrl+F)'),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'bookmarks',
                    child: Row(
                      children: [
                        const Icon(Icons.bookmarks_rounded, size: 17),
                        const SizedBox(width: 8),
                        Text('金句书签集 ($bookmarkCount)'),
                      ],
                    ),
                  ),
                  const PopupMenuItem<String>(
                    value: 'checkpoints',
                    child: Row(
                      children: [
                        Icon(Icons.flag_rounded, size: 17),
                        SizedBox(width: 8),
                        Text('Galgame 剧情存档 / 多世界线'),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(height: 6),
                  const PopupMenuItem<String>(
                    value: 'export_novel',
                    child: Row(
                      children: [
                        Icon(Icons.auto_stories_rounded, size: 17),
                        SizedBox(width: 8),
                        Text('导出轻小说电子书 (HTML/MD/TXT)'),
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
                ],
                child: Container(
                  width: 30,
                  height: 30,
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
                    size: 16,
                    color: character.accentColor,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: prefs.readingMode == ReadingMode.immersive
                    ? '当前：沉浸小说模式（点击切气泡）'
                    : '当前：现代气泡模式（点击切沉浸小说）',
                visualDensity: VisualDensity.compact,
                constraints:
                    const BoxConstraints.tightFor(width: 30, height: 30),
                padding: EdgeInsets.zero,
                onPressed: onToggleReadingMode,
                icon: Icon(
                  prefs.readingMode == ReadingMode.immersive
                      ? Icons.auto_stories_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 18,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                key: const Key('desktop_chat_inspector_btn'),
                tooltip: showInspector ? '收起右侧控制台' : '展开右侧会话与世界书控制台',
                visualDensity: VisualDensity.compact,
                constraints:
                    const BoxConstraints.tightFor(width: 30, height: 30),
                padding: EdgeInsets.zero,
                onPressed: onToggleInspector,
                icon: Icon(
                  Icons.tune_rounded,
                  size: 18.5,
                  color:
                      showInspector ? character.accentColor : tokens.primaryText,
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
            height: 32,
            width: widget.compactIconOnly ? 32 : null,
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
  });

  final String activeCharacterId;
  final List<CharacterCardModel> allCharacters;
  final List<String> recentIds;
  final List<String> pinnedIds;
  final ValueChanged<String> onSelectCharacter;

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
    );
  }
}
