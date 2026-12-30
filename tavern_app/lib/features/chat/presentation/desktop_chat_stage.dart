import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/audio/ambient_sound_service.dart';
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
import '../../companion/presentation/companion_controller.dart';
import '../../fun_modes/presentation/memories_and_achievements_screen.dart';
import '../../image_gen/domain/image_gen_models.dart';
import '../../image_gen/presentation/image_gen_controller.dart';
import '../../image_gen/presentation/image_gen_studio_widgets.dart';
import '../../play_modes/presentation/inner_thought_and_diary_sheets.dart';
import '../../plugins/presentation/plugin_controller.dart';
import '../../plugins/presentation/widgets/floating_plugin_overlay.dart';
import '../../presets/presentation/preset_controller.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/model_switcher_sheet.dart';
import '../domain/chat_message.dart';
import '../domain/chat_studio_models.dart';
import 'chat_controller.dart';
import 'chat_scroll_anchor.dart';
import 'widgets/card_status_hud_sheet.dart';
import 'widgets/character_voice_sheet.dart';
import 'widgets/chat_chronicle_and_gifts_sheets.dart';
import 'widgets/chat_delights_sheets.dart';
import 'widgets/chat_input_bar.dart';
import 'widgets/chat_rp_tools_sheets.dart';
import 'widgets/cinematic_reveal_widgets.dart';
import 'widgets/context_compiler_and_state_sheets.dart';
import 'widgets/memory_vault_sheet.dart';
import 'widgets/regex_workshop_sheet.dart';
import 'widgets/galgame_theater_stage.dart';
import 'widgets/message_item.dart';
import 'widgets/right_dock_status_panel.dart';
import 'widgets/session_control_drawer.dart';
import 'widgets/stage_micro_fx.dart';
import 'widgets/tavern_phone_and_impersonate_sheets.dart';
import 'widgets/worldline_and_group_sheets.dart';

part 'desktop_chat_portrait_wing.dart';
part 'desktop_chat_header_widgets.dart';

/// 墨屿酒馆 · 电脑桌面端三栏 Galgame 剧场聊天室（宽度 >= 960 自动启用）
/// - 左翼：无消息遮挡的角色动态/Live2D/2.5D微呼吸专属立绘舞台 + 实时好感度/地点/心境状态浮岛（可一键折叠）
/// - 中枢：黄金阅读宽度（<= 820px）通透毛玻璃剧情舞台 + 底部宽幅创作输入台
/// - 右翼：常驻可折叠的会话、世界书、记忆、预设与外观实时控制台（100% 复用 SessionControlDrawer）
class DesktopChatStage extends ConsumerStatefulWidget {
  const DesktopChatStage({
    super.key,
    required this.character,
    required this.live2dController,
    this.autoOpenNewChat = false,
  });

  final CharacterCardModel character;
  final TavernLive2dController live2dController;
  final bool autoOpenNewChat;

  @override
  ConsumerState<DesktopChatStage> createState() => _DesktopChatStageState();
}

class _DesktopChatStageState extends ConsumerState<DesktopChatStage>
    with WidgetsBindingObserver {
  /// 旅伴速切条是否已由用户主动展开常驻（默认平时隐藏，点开后跨切换角色保持常驻直到再次点击收起）
  static bool _recentCompanionsStripPinned = false;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _showPortraitWing = true;
  bool _showRecentCompanionsStrip = _recentCompanionsStripPinned;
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
  late final ChatScrollAnchorCoordinator _scrollAnchor =
      ChatScrollAnchorCoordinator(scrollController: _chatScrollController);

  // 阶段 C：剧情全文搜索 (Ctrl+F) + 金句书签
  bool _showSearchBar = false;
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  List<String> _searchMatchIds = const <String>[];
  int _activeSearchOrder = 0;
  Set<String> _bookmarkedIds = <String>{};
  // 多角色群聊：当前轮次被 @点名 的角色 ID 集合
  final Set<String> _selectedGroupMentionIds = <String>{};
  // 静谧赏画生成态控制：生成期间自动隐去文字展现背景立绘，生成完毕后优雅浮现新消息
  bool _peekDuringGeneration = false;
  String? _justRevealedMessageId;
  int _revealNonce = 0;
  // Esc 停止生成防误触（优先关闭搜索条/纯赏画，停止生成需 2.5 秒内双击 Esc 确认）
  bool _escapeStopArmed = false;
  Timer? _escapeStopResetTimer;
  final ValueNotifier<String?> _externalInputSeed = ValueNotifier<String?>(null);
  bool _autoNewChatTriggered = false;
  Timer? _crossDeviceSyncTimer;
  CardStatusBundle? _cardStatusBundle;
  String _loadedCardStatusChatId = '';
  bool _cardHudCollapsed = false;
  // 右侧工具栏 / 状态栏自定义可拉伸宽度（工具箱与状态栏/插件终端分别独立持久化）
  double? _customInspectorToolsWidth;
  double? _customInspectorStatusWidth;
  bool _draggingInspectorWidth = false;

  static const String _kPrefInspectorToolsWidth = 'desktop_inspector_width_tools';
  static const String _kPrefInspectorStatusWidth = 'desktop_inspector_width_status';

  Future<void> _loadInspectorWidths() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final tw = sp.getDouble(_kPrefInspectorToolsWidth);
      final sw = sp.getDouble(_kPrefInspectorStatusWidth);
      if (!mounted) return;
      if (tw != null || sw != null) {
        setState(() {
          if (tw != null && tw >= 260 && tw <= 2200) {
            _customInspectorToolsWidth = tw;
          }
          if (sw != null && sw >= 260 && sw <= 2200) {
            _customInspectorStatusWidth = sw;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _saveInspectorWidth(bool isStatusMode, double? width) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final key =
          isStatusMode ? _kPrefInspectorStatusWidth : _kPrefInspectorToolsWidth;
      if (width == null) {
        await sp.remove(key);
      } else {
        await sp.setDouble(key, width);
      }
    } catch (_) {}
  }

  Future<void> _refreshCardStatus(String? chatId, {bool force = false}) async {
    final cleanId = (chatId ?? '').trim();
    if (cleanId.isEmpty) return;
    if (!force &&
        _loadedCardStatusChatId == cleanId &&
        _cardStatusBundle != null) {
      return;
    }
    _loadedCardStatusChatId = cleanId;
    final fetched = await fetchChatCardStatus(cleanId);
    if (!mounted || fetched == null) return;
    setState(() => _cardStatusBundle = fetched);
  }

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  CharacterVoiceController? _voiceCtrl;

  void _onChatScroll() {
    if (_scrollAnchor.handleScrollUpdate() && mounted) {
      setState(() {});
    }
  }

  void _scrollToBottom() {
    _scrollAnchor.scrollToBottom();
    if (mounted) setState(() {});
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

  void _disarmEscapeStop() {
    _escapeStopResetTimer?.cancel();
    _escapeStopResetTimer = null;
    _escapeStopArmed = false;
  }

  bool _handleStageEscape() {
    if (!mounted) return false;
    // 优先关闭搜索条与纯享立绘写真，避免关闭浮层或输入法选词时误杀正在进行的生成
    if (_showSearchBar) {
      _closeSearchBar();
      return true;
    }
    if (_purePortraitShowcase) {
      _exitPurePortraitIfActive();
      return true;
    }
    final session = ref.read(chatSessionProvider(widget.character.id));
    if (session.isGenerating) {
      if (_escapeStopArmed) {
        _disarmEscapeStop();
        ref
            .read(chatSessionProvider(widget.character.id).notifier)
            .stopGeneration();
        return true;
      }
      _escapeStopArmed = true;
      _escapeStopResetTimer?.cancel();
      _escapeStopResetTimer = Timer(const Duration(milliseconds: 2500), () {
        _escapeStopResetTimer = null;
        _escapeStopArmed = false;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('正在生成对话，2.5 秒内再按一次 Esc 确认停止'),
            duration: Duration(milliseconds: 2200),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return true;
    }
    return false;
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
    unawaited(_scrollAnchor.jumpToMessage(messageId, messages));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voiceCtrl = ref.read(characterVoiceProvider.notifier);
    _chatScrollController.addListener(_onChatScroll);
    desktopLiveDragResizingNotifier.addListener(_handleLiveDragEnd);
    desktopEscapeInterceptor = _handleStageEscape;
    unawaited(_loadBookmarks());
    unawaited(_loadInspectorWidths());
    Future.microtask(() {
      if (!mounted) return;
      unawaited(
        ref
            .read(chatSessionProvider(widget.character.id).notifier)
            .refreshRemoteSession(silent: true),
      );
      unawaited(
        ref
            .read(imageGenControllerProvider.notifier)
            .refreshConfig(characterId: widget.character.id),
      );
    });
    if (!_isWidgetTest) {
      _crossDeviceSyncTimer = Timer.periodic(
        const Duration(seconds: 15),
        (_) {
          if (!mounted) return;
          unawaited(
            ref
                .read(chatSessionProvider(widget.character.id).notifier)
                .checkForRemoteUpdates(),
          );
        },
      );
    }
  }

  @override
  void didUpdateWidget(covariant DesktopChatStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.character.id != widget.character.id) {
      _cardStatusBundle = null;
      _loadedCardStatusChatId = '';
      _cardHudCollapsed = false;
      _scrollAnchor.resetForCharacterSwitch();
      _selectedGroupMentionIds.clear();
      _closeSearchBar();
      unawaited(_loadBookmarks());
      Future.microtask(() {
        if (!mounted) return;
        unawaited(
          ref
              .read(chatSessionProvider(widget.character.id).notifier)
              .refreshRemoteSession(silent: true, bypassThrottle: true),
        );
        unawaited(
          ref
              .read(imageGenControllerProvider.notifier)
              .refreshConfig(characterId: widget.character.id),
        );
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    ref
        .read(chatSessionProvider(widget.character.id).notifier)
        .onAppLifecycleChanged(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _crossDeviceSyncTimer?.cancel();
    if (identical(desktopEscapeInterceptor, _handleStageEscape)) {
      desktopEscapeInterceptor = null;
    }
    _disarmEscapeStop();
    _chatScrollController.removeListener(_onChatScroll);
    _chatScrollController.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _externalInputSeed.dispose();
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
        unawaited(
          ref
              .read(imageGenControllerProvider.notifier)
              .refreshConfig(characterId: activeChar.id),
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
    if ((session.remoteChatId ?? '').isNotEmpty &&
        _loadedCardStatusChatId != session.remoteChatId) {
      Future.microtask(() {
        if (mounted) unawaited(_refreshCardStatus(session.remoteChatId));
      });
    }
    final controller = ref.read(chatSessionProvider(activeChar.id).notifier);
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);

    // 监听新剧情回复完成：若玩家开启「自动朗读」，自动提取台词与情绪深情念出；
    // 同时在用户上翻查阅旧消息期间统计底部新消息数，不强行拉走阅读视口。
    ref.listen<ChatSessionState>(chatSessionProvider(activeChar.id),
        (prev, next) {
      if ((next.remoteChatId ?? '').isNotEmpty &&
          next.remoteChatId != _loadedCardStatusChatId) {
        unawaited(_refreshCardStatus(next.remoteChatId));
      }
      if (_scrollAnchor.observeMessages(next.messages) && mounted) {
        setState(() {});
      }
      if (prev?.isGenerating != true && next.isGenerating && mounted) {
        setState(() => _peekDuringGeneration = false);
      }
      if (prev?.isGenerating == true && !next.isGenerating) {
        _disarmEscapeStop();
        final msgs = next.messages;
        if (mounted) {
          setState(() {
            _peekDuringGeneration = false;
            if (msgs.isNotEmpty &&
                msgs.last.role == MessageRole.assistant &&
                !msgs.last.isStreaming &&
                msgs.last.content.trim().isNotEmpty) {
              _justRevealedMessageId = msgs.last.id;
              _revealNonce++;
            }
          });
        }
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
      if (prev != null &&
          next.completedAssistantNonce != prev.completedAssistantNonce) {
        final remoteChatId = next.remoteChatId ?? '';
        if (remoteChatId.isNotEmpty) {
          unawaited(_refreshCardStatus(remoteChatId, force: true));
          final targetId = next.lastCompletedAssistantMessageId;
          ChatMessage? targetMsg;
          if (targetId != null && targetId.isNotEmpty) {
            for (final m in next.messages.reversed) {
              if (m.id == targetId) {
                targetMsg = m;
                break;
              }
            }
          }
          targetMsg ??= next.messages.isNotEmpty ? next.messages.last : null;
          if (targetMsg != null &&
              targetMsg.role == MessageRole.assistant &&
              targetMsg.content.trim().isNotEmpty) {
            final msgToDraw = targetMsg;
            Future<void> runAutoDraw({bool isRetry = false}) async {
              var imgState = ref.read(imageGenControllerProvider);
              if (!isRetry && !imgState.loaded && !imgState.loading) {
                await ref
                    .read(imageGenControllerProvider.notifier)
                    .refreshConfig(characterId: activeChar.id);
                if (!mounted) return;
                imgState = ref.read(imageGenControllerProvider);
              }
              if ((!isRetry && !imgState.config.autoGenerate) ||
                  imgState.isGeneratingForMessage(msgToDraw.id)) {
                return;
              }
              try {
                final liveChar = ref
                        .read(characterListProvider.notifier)
                        .getById(activeChar.id) ??
                    activeChar;
                final livePrefs = ref.read(uiPreferencesProvider);
                final refPortraitUrl = resolveActivePortraitReferenceUrl(
                  liveChar,
                  perCharacterBackgroundUrl:
                      livePrefs.chatBackgroundByCharacter[liveChar.id],
                  perCharacterBackgroundMeta:
                      livePrefs.backgroundMetaByKey['char:${liveChar.id}'],
                );
                final msgStatus = msgToDraw.statusData;
                final statusPayload = msgStatus == null
                    ? null
                    : <String, dynamic>{
                        if (msgStatus.timeText.trim().isNotEmpty)
                          'timeText': msgStatus.timeText.trim(),
                        if (msgStatus.location.trim().isNotEmpty)
                          'location': msgStatus.location.trim(),
                        if (msgStatus.mood.trim().isNotEmpty)
                          'mood': msgStatus.mood.trim(),
                      };
                final res = await ref
                    .read(imageGenControllerProvider.notifier)
                    .generateIllustration(
                      chatId: remoteChatId,
                      messageId: msgToDraw.id,
                      characterId: liveChar.id,
                      // 留空由服务端按写词模式统一融合画风、外貌与当前剧情，避免绕过独立写词模型
                      prompt: '',
                      sceneText: msgToDraw.content,
                      referencePortraitUrl: refPortraitUrl,
                      statusData: statusPayload,
                    );
                controller.appendMessageIllustration(
                  msgToDraw.id,
                  res.illustration,
                );
                if (res.cost > 0) {
                  unawaited(
                    ref.read(authControllerProvider.notifier).refreshProfile(),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.maybeOf(context)
                    ?..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        duration: const Duration(seconds: 5),
                        persist: false,
                        showCloseIcon: true,
                        content: Text('自动剧情生图未完成：$e'),
                        action: SnackBarAction(
                          label: '立即重试',
                          onPressed: () =>
                              unawaited(runAutoDraw(isRetry: true)),
                        ),
                      ),
                    );
                }
              }
            }

            unawaited(runAutoDraw());
          }
        }
      }
    });
    ref.listen<CharacterVoicePlaybackState>(characterVoiceProvider,
        (prev, next) {
      if (next.lastError.isNotEmpty && next.lastError != prev?.lastError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(next.lastError)),
        );
      } else if (next.lastNotice.isNotEmpty &&
          next.lastNotice != prev?.lastNotice) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 6),
              behavior: SnackBarBehavior.floating,
              content: Text(next.lastNotice),
            ),
          );
      }
    });

    final messages = session.messages;
    final latestAssistantId =
        messages.isNotEmpty && messages.last.role == MessageRole.assistant
            ? messages.last.id
            : null;
    // 多角色群聊激活时，左翼动态立绘自动联动当前正在发言/刚发言的在场角色！
    CharacterCardModel stagePortraitChar = activeChar;
    final activeSpeakerId = session.activeSpeakerCharacterId ??
        (messages.isNotEmpty ? messages.last.speakerCharacterId : null);
    if (session.groupConfig.isGroupActive &&
        activeSpeakerId != null &&
        activeSpeakerId.isNotEmpty) {
      for (final c in allCharacters) {
        if (c.id == activeSpeakerId) {
          stagePortraitChar = c;
          break;
        }
      }
    }
    CharacterCardModel resolveVoiceCharacterFor(ChatMessage msg) {
      final sid = msg.speakerCharacterId;
      if (sid != null && sid.isNotEmpty) {
        for (final c in allCharacters) {
          if (c.id == sid) return c;
        }
      }
      return activeChar;
    }

    void openContextCompiler() {
      showContextCompilerDialog(
        context: context,
        characterName: activeChar.name,
        accentColor: activeChar.accentColor,
        onCompile: ({simulateLimitTokens, previewConfig}) =>
            controller.compileContextAst(
          simulateLimitTokens: simulateLimitTokens,
          previewConfig: previewConfig,
        ),
        onSaveConfig: controller.saveCompilerConfig,
      );
    }

    void openStoryStateStudio() {
      showStoryStateStudioDialog(
        context: context,
        characterName: activeChar.name,
        accentColor: activeChar.accentColor,
        onFetchState: controller.fetchStoryState,
        onUpdateState: controller.updateStoryState,
        onRollbackVersion: controller.rollbackStoryState,
      );
    }

    late final void Function({String? forkMessageId, int? forkFloor})
        openWorldlineTree;

    Future<bool> openStartNewChatDialog() async {
      if (session.isGenerating) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('当前正在生成回复，请先停止后再开启新聊天')),
        );
        return false;
      }
      final openings = <String>[
        if (activeChar.openingMessage.trim().isNotEmpty)
          activeChar.openingMessage,
        ...activeChar.alternateGreetings.where((e) => e.trim().isNotEmpty),
      ];
      final choice = await showStartNewChatDialog(
        context,
        characterName: activeChar.name,
        accentColor: activeChar.accentColor,
        openingGreetings: openings,
        currentMessageCount: messages.length,
      );
      if (choice == null || !context.mounted) return false;
      final ok = await controller.startNewChat(
        title: choice.title,
        archiveCurrent: choice.archiveCurrent,
        openingBranchIndex: choice.openingBranchIndex,
      );
      if (!context.mounted) return false;
      if (ok) {
        final draftKey =
            '${currentUser?.id ?? 'guest'}::${activeChar.id}${session.remoteChatId != null ? '::${session.remoteChatId}' : ''}';
        unawaited(ChatDraftStore.instance.remove(draftKey));
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 4),
              persist: false,
              content: Text(
                choice.archiveCurrent
                    ? '✨ 已为「${activeChar.name}」开启新聊天，原对话已自动归档'
                    : (openings.isNotEmpty
                        ? '✨ 已清空当前对话并从开场白重新开始'
                        : '✨ 已清空当前对话，可直接输入开启新剧情'),
              ),
              action: choice.archiveCurrent
                  ? SnackBarAction(
                      label: '历史对话',
                      onPressed: () => openWorldlineTree(),
                    )
                  : null,
            ),
          );
      }
      return ok;
    }

    Future<bool> openImportJsonlDialog() {
      return showImportChatJsonlDialog(
        context: context,
        characterName: activeChar.name,
        onImport: ({
          required String content,
          required String mode,
          required String worldlineName,
          required String filename,
        }) =>
            controller.importChatJsonl(
          content: content,
          mode: mode,
          worldlineName: worldlineName,
          filename: filename,
        ),
      );
    }

    openWorldlineTree = ({String? forkMessageId, int? forkFloor}) {
      showWorldlineTreeDialog(
        context: context,
        characterName: activeChar.name,
        accentColor: activeChar.accentColor,
        prefillForkMessageId: forkMessageId,
        prefillForkFloor: forkFloor,
        onFetchTree: controller.fetchWorldlineTree,
        onCreateFork: ({
          required String name,
          required String tag,
          required String summary,
          String? forkFromMessageId,
          bool switchImmediately = true,
        }) =>
            controller.forkWorldline(
          name: name,
          tag: tag,
          summary: summary,
          forkFromMessageId: forkFromMessageId,
          switchImmediately: switchImmediately,
        ),
        onSwitchWorldline: controller.switchWorldline,
        onDiffWorldlines: controller.diffWorldlines,
        onMergeNodeToActive: controller.mergeWorldlineNode,
        onDeleteWorldline: controller.deleteWorldline,
        onStartNewChat: openStartNewChatDialog,
        onImportJsonl: openImportJsonlDialog,
      );
    };

    if (widget.autoOpenNewChat && !_autoNewChatTriggered) {
      _autoNewChatTriggered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(openStartNewChatDialog());
        }
      });
    }

    void openGroupTheater() {
      showGroupTheaterDialog(
        context: context,
        primaryCharacter: activeChar,
        allCharacters: allCharacters,
        currentConfig: session.groupConfig,
        accentColor: activeChar.accentColor,
        onSaveConfig: ({
          required bool enabled,
          required List<String> memberCharacterIds,
          required GroupTurnPolicy turnPolicy,
          required List<String> mutedCharacterIds,
        }) =>
            controller.saveGroupConfig(
          enabled: enabled,
          memberCharacterIds: memberCharacterIds,
          turnPolicy: turnPolicy,
          mutedCharacterIds: mutedCharacterIds,
        ),
      );
    }

    Future<void> triggerIllustrationForMessage(
      ChatMessage msg, {
      bool forceOpenComposer = false,
      bool forceDirect = false,
      String initialPrompt = '',
      String initialNegative = '',
    }) async {
      final imgState = ref.read(imageGenControllerProvider);
      final liveChar = ref
              .read(characterListProvider.notifier)
              .getById(activeChar.id) ??
          activeChar;
      final livePrefs = ref.read(uiPreferencesProvider);
      final refPortraitUrl = resolveActivePortraitReferenceUrl(
        liveChar,
        perCharacterBackgroundUrl:
            livePrefs.chatBackgroundByCharacter[liveChar.id],
        perCharacterBackgroundMeta:
            livePrefs.backgroundMetaByKey['char:${liveChar.id}'],
      );
      final altBgUrl = resolvePerCharacterBackgroundImageUrl(
        livePrefs.chatBackgroundByCharacter[liveChar.id],
        livePrefs.backgroundMetaByKey['char:${liveChar.id}'],
      );
      final chatId = session.remoteChatId ?? '';
      final speakerName = msg.speakerName?.trim().isNotEmpty == true
          ? msg.speakerName!
          : liveChar.name;
      final prevFailure = imgState.failureForMessage(msg.id);
      final msgStatus = msg.statusData;
      final statusPayload = msgStatus == null
          ? null
          : <String, dynamic>{
              if (msgStatus.timeText.trim().isNotEmpty)
                'timeText': msgStatus.timeText.trim(),
              if (msgStatus.location.trim().isNotEmpty)
                'location': msgStatus.location.trim(),
              if (msgStatus.mood.trim().isNotEmpty)
                'mood': msgStatus.mood.trim(),
            };
      final preferInline = imgState.config.promptWriterMode == 'inline_tag';
      final seedPrompt = initialPrompt.isNotEmpty
          ? initialPrompt
          : ((forceOpenComposer && (prevFailure?.prompt.isNotEmpty ?? false))
              ? prevFailure!.prompt
              : (preferInline ? msg.inlineImagePrompt : ''));
      final seedNegative = initialNegative.isNotEmpty
          ? initialNegative
          : (forceOpenComposer ? (prevFailure?.negativePrompt ?? '') : '');
      final shouldOpenComposer = forceOpenComposer ||
          chatId.isEmpty ||
          (!forceDirect && imgState.config.confirmBeforeGenerate);
      if (shouldOpenComposer) {
        await showStoryIllustrationComposerSheet(
          context,
          chatId: chatId,
          messageId: msg.id,
          characterId: liveChar.id,
          characterName: speakerName,
          accentColor: liveChar.accentColor,
          sceneText: msg.content,
          initialPrompt: seedPrompt,
          initialNegative: seedNegative,
          referencePortraitUrl: refPortraitUrl,
          alternateBackgroundUrl: altBgUrl,
          statusData: statusPayload,
          onIllustrationGenerated: (item) =>
              controller.appendMessageIllustration(msg.id, item),
          onWalletBalanceChanged: () => unawaited(
            ref.read(authControllerProvider.notifier).refreshProfile(),
          ),
        );
        return;
      }
      if (imgState.isGeneratingForMessage(msg.id)) return;
      try {
        final res = await ref
            .read(imageGenControllerProvider.notifier)
            .generateIllustration(
              chatId: chatId,
              messageId: msg.id,
              characterId: liveChar.id,
              // 非手动显式传入时留空，让服务端统一校验并套用画风/外貌与当前剧情写词
              prompt: initialPrompt,
              negativePrompt: seedNegative,
              sceneText: msg.content,
              referencePortraitUrl: refPortraitUrl,
              statusData: statusPayload,
            );
        controller.appendMessageIllustration(msg.id, res.illustration);
        if (res.cost > 0) {
          unawaited(
            ref.read(authControllerProvider.notifier).refreshProfile(),
          );
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                res.cost > 0
                    ? '🎨 剧情插画绘制完成！（扣除 ¥${res.cost.toStringAsFixed(2)}）'
                    : '🎨 剧情插画绘制完成并已挂在消息下方！',
              ),
            ),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                duration: const Duration(seconds: 5),
                persist: false,
                showCloseIcon: true,
                content: Text('生图失败：$e'),
                action: SnackBarAction(
                  label: '立即重试',
                  onPressed: () => unawaited(
                    triggerIllustrationForMessage(msg, forceDirect: true),
                  ),
                ),
              ),
            );
        }
      }
    }

    Future<void> handleDeleteIllustration(
      ChatMessage msg,
      MessageIllustrationItem item,
    ) async {
      final chatId = session.remoteChatId ?? '';
      if (chatId.isEmpty) {
        final kept =
            msg.illustrations.where((e) => e.id != item.id).toList();
        controller.replaceMessageIllustrations(msg.id, kept);
        return;
      }
      try {
        final remaining = await ref
            .read(imageGenControllerProvider.notifier)
            .deleteIllustration(
              chatId: chatId,
              messageId: msg.id,
              illustrationId: item.id,
            );
        controller.replaceMessageIllustrations(msg.id, remaining);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('删除插画失败：$e')),
          );
        }
      }
    }

    void handleUseIllustrationAsBackground(String imageUrl) {
      final resolvedUrl = resolveIllustrationUrl(imageUrl);
      if (resolvedUrl.isEmpty) return;
      ref
          .read(uiPreferencesProvider.notifier)
          .setCharacterChatBackground(activeChar.id, resolvedUrl);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('🖼️ 已将此张剧情插画设为「${activeChar.name}」的剧场背景'),
          ),
        );
      }
    }
    final latestStatus = _findLatestStatus(messages);

    String buildRecentContextSnippet() {
      final tail = messages.length > 6
          ? messages.sublist(messages.length - 6)
          : messages;
      return tail
          .where((m) => m.content.trim().isNotEmpty)
          .map(
            (m) =>
                '${m.role == MessageRole.assistant ? activeChar.name : (currentUser?.nickname ?? '旅人')}: ${m.content.trim()}',
          )
          .join('\n');
    }

    void openPhonePeek() {
      showCharacterPhonePeekSheet(
        context,
        characterId: activeChar.id,
        characterName: activeChar.name,
        accentColor: activeChar.accentColor,
        recentContext: buildRecentContextSnippet(),
        affinity: session.enableAffinity ? latestStatus?.affinity : null,
        location: latestStatus?.location ?? '',
        mood: latestStatus?.mood ?? '',
        userName: currentUser?.nickname ?? '旅人',
        onMentionInChat: (snippet) {
          _externalInputSeed.value = snippet;
        },
      );
    }

    void openImpersonateSheet() {
      showImpersonateComposerSheet(
        context,
        characterId: activeChar.id,
        characterName: activeChar.name,
        accentColor: activeChar.accentColor,
        recentContext: buildRecentContextSnippet(),
        onFillInput: (snippet) {
          _externalInputSeed.value = snippet;
        },
        onSendDirectly: (snippet) {
          if (!session.isGenerating) {
            unawaited(controller.sendUserMessage(snippet));
          }
        },
      );
    }

    Future<void> continueMessageWithUndo(ChatMessage targetMsg) async {
      if (session.isGenerating) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('✍️ 正在紧贴末尾无缝续写剧情…'),
          duration: Duration(seconds: 2),
        ),
      );
      final res = await controller.continueAssistantMessage(targetMsg.id);
      if (!context.mounted) return;
      messenger.hideCurrentSnackBar();
      if (res.ok && res.previousContent != null) {
        final prev = res.previousContent!;
        messenger.showSnackBar(
          SnackBar(
            content: const Text('✍️ 已无缝续写并拼接至本段末尾'),
            duration: const Duration(seconds: 5),
            persist: false,
            action: SnackBarAction(
              label: '撤销续写',
              onPressed: () {
                unawaited(controller.editMessage(targetMsg.id, prev));
              },
            ),
          ),
        );
      }
    }

    void continueLatestAssistant() {
      final latestAssistant = messages.cast<ChatMessage?>().lastWhere(
            (m) =>
                m?.role == MessageRole.assistant &&
                !m!.isStreaming &&
                m.content.trim().isNotEmpty,
            orElse: () => null,
          );
      if (latestAssistant != null) {
        unawaited(continueMessageWithUndo(latestAssistant));
      }
    }
    final metrics = TavernAdaptiveMetrics.of(context);
    final size = metrics.viewportSize;
    final screenW = size.width;
    final isCompactDesktop = isCompactDesktopLayout(context);
    final compactChrome = metrics.shouldCollapseSecondaryChrome;
    final hideDialogueForPortrait = prefs.cinematicRevealGeneration &&
        session.isGenerating &&
        !_peekDuringGeneration;
    // 960~1179px（及 Windows 窄窗 < 1180px）下右侧控制面板走悬浮侧滑抽屉，避免左中右三栏硬挤把中枢压扁
    final useDrawerInspector =
        isCompactDesktop || screenW < kCompactDesktopBreakpoint;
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

    final dockStatusSources = collectRightDockStatusSources(
      ref.watch(pluginCenterProvider).plugins,
      _cardStatusBundle,
    );
    final bool dockIsStatusMode = dockStatusSources.isNotEmpty &&
        ref.watch(rightDockModeProvider) == RightDockTabMode.status;
    final Set<String> rightDockedPluginIds = (showInspector && dockIsStatusMode)
        ? dockStatusSources
            .where((s) =>
                s.kind == RightDockStatusSourceKind.pluginSandbox &&
                s.plugin != null)
            .map((s) => s.plugin!.id)
            .toSet()
        : const <String>{};
    final double defaultInspectorWidth =
        dockIsStatusMode ? (screenW * 0.27).clamp(336.0, 392.0) : 306.0;
    final double stagePad = compactChrome ? 6.0 : (isCompactDesktop ? 10.0 : 14.0);
    const double minInspectorWidth = 280.0;
    const double inspectorSplitHandleWidth = 14.0;
    // 严格为中枢聊天主舞台预留顶栏与安全余量（普通桌面 540px，触控大屏 580px），彻底杜绝拉宽右侧栏时中枢顶栏溢出
    final double minChatStageWidth = metrics.isTouchTablet ? 580.0 : 540.0;
    final double maxInspectorWidth = math.max(
      minInspectorWidth,
      math.min(
        screenW * 0.68,
        screenW - stagePad * 2 - inspectorSplitHandleWidth - minChatStageWidth,
      ),
    );
    final double? activeCustomInspectorWidth = dockIsStatusMode
        ? _customInspectorStatusWidth
        : _customInspectorToolsWidth;
    final double rightInspectorPanelWidth =
        (activeCustomInspectorWidth ?? defaultInspectorWidth)
            .clamp(minInspectorWidth, maxInspectorWidth);

    void cycleInspectorWidthPreset() {
      HapticFeedback.selectionClick();
      _triggerInspectorAnimation();
      final cur = rightInspectorPanelWidth;
      double? nextW;
      if (cur < 460) {
        nextW = 540.0.clamp(minInspectorWidth, maxInspectorWidth);
      } else if (cur < 680 && maxInspectorWidth >= 700) {
        nextW = 780.0.clamp(minInspectorWidth, maxInspectorWidth);
      } else {
        nextW = null; // 恢复默认舒适宽度
      }
      setState(() {
        if (dockIsStatusMode) {
          _customInspectorStatusWidth = nextW;
        } else {
          _customInspectorToolsWidth = nextW;
        }
      });
      unawaited(_saveInspectorWidth(dockIsStatusMode, nextW));
    }

    void handleDesktopSandboxSlash(String cmd) {
      dispatchPluginSandboxSlashCommand(
        cmd,
        isGenerating: session.isGenerating,
        onSend: (text) async {
          final ok = await controller.sendUserMessage(text);
          if (ok) _scrollAnchor.scrollOnSendIfFollowing();
          return ok;
        },
        onSetInput: (text) => _externalInputSeed.value = text,
        onEcho: (text) {
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(text)),
          );
        },
        onContinue: continueLatestAssistant,
        onStartNewChat: () => unawaited(openStartNewChatDialog()),
        onRegenerate: controller.regenerateLastAssistantMessage,
      );
    }

    Future<void> openDesktopFullCardStatusHud() async {
      CardStatusBundle? bundle = _cardStatusBundle;
      final cid = (session.remoteChatId ?? '').trim();
      if (bundle == null && cid.isNotEmpty) {
        bundle = await fetchChatCardStatus(cid);
        if (mounted && bundle != null) {
          setState(() => _cardStatusBundle = bundle);
        }
      }
      if (!context.mounted) return;
      final resolved = bundle ??
          CardStatusBundle(
            chatId: cid,
            characterId: activeChar.id,
            characterName: activeChar.name,
            worldbookCount: activeChar.lorebookCount,
          );
      await showCardStatusHudDialog(
        context: context,
        initialBundle: resolved,
        accentColor: activeChar.accentColor,
        userName: currentUser?.nickname ?? '旅人',
        onBundleUpdated: (updated) {
          if (mounted) {
            setState(() => _cardStatusBundle = updated);
          }
        },
        onSlashCommand: handleDesktopSandboxSlash,
      );
    }

    const double minCentralWidth = 560.0;
    final double inspectorWidth =
        showInspector ? (rightInspectorPanelWidth + inspectorSplitHandleWidth) : 0.0;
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
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            showChatCheckpointsDialog(
              context: context,
              characterName: activeChar.name,
              controller: controller,
            ),
        const SingleActivator(
          LogicalKeyboardKey.keyR,
          control: true,
          shift: true,
        ): () {
          if (!session.isGenerating) {
            unawaited(controller.regenerateLastAssistantMessage());
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
          if (!session.isGenerating && latestAssistantId != null) {
            unawaited(controller.swipeBranch(latestAssistantId, -1));
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () {
          if (!session.isGenerating && latestAssistantId != null) {
            unawaited(controller.swipeBranch(latestAssistantId, 1));
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyF, alt: true):
            _toggleCinemaFocusMode,
        const SingleActivator(LogicalKeyboardKey.keyP, alt: true): () =>
            _openThemeWorkshop(prefs),
        const SingleActivator(LogicalKeyboardKey.keyH, alt: true):
            _togglePurePortraitShowcase,
        const SingleActivator(LogicalKeyboardKey.keyT, alt: true):
            _toggleCrystalBackdropMode,
        if (_showSearchBar || _purePortraitShowcase || session.isGenerating)
          const SingleActivator(LogicalKeyboardKey.escape): _handleStageEscape,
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
                onStartNewChat: () => unawaited(openStartNewChatDialog()),
                onOpenWorldlines: () => openWorldlineTree(),
                cardStatusBundle: _cardStatusBundle,
                onSlashCommand: handleDesktopSandboxSlash,
                onRefreshCardStatus: () => unawaited(
                  _refreshCardStatus(session.remoteChatId, force: true),
                ),
                onOpenFullCardStatus: () =>
                    unawaited(openDesktopFullCardStatusHud()),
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
                // 1. 全屏剧场氛围环境背景（双比例横版自动联动 + 溶图转场 + 呼吸极光 + 鼠标 3D 视差 + 清透光幕 + 剧情场景天气粒子联动）
                ValueListenableBuilder<AmbientSoundState>(
                  valueListenable: AmbientSoundController.instance,
                  builder: (context, ambientState, _) {
                    final latestAssistantText = () {
                      for (var i = messages.length - 1; i >= 0; i--) {
                        if (messages[i].role == MessageRole.assistant &&
                            messages[i].content.trim().isNotEmpty) {
                          return messages[i].content;
                        }
                      }
                      return '';
                    }();
                    final detectedScene = SceneAmbientDetector.detect(
                      latestText: latestAssistantText,
                      status: latestStatus,
                    );
                    final effectOverride = (ambientState.autoSceneWeather &&
                            detectedScene != null)
                        ? detectedScene.effectType
                        : null;
                    return ValueListenableBuilder<Offset>(
                      valueListenable: _pointerParallaxNotifier,
                      builder: (context, parallax, _) =>
                          _DesktopChatEnvironmentBackdrop(
                        key: const Key('desktop_chat_backdrop'),
                        preset: prefs.preset,
                        character: activeChar,
                        resolvedBackdropUrl: resolvedBackdropUrl,
                        resolvedBackdropMeta: resolvedBackdropMeta,
                        dimOpacity:
                            (_purePortraitShowcase || hideDialogueForPortrait)
                                ? 0.0
                                : prefs.backdropDim,
                        crystalMode: _crystalBackdropMode ||
                            _purePortraitShowcase ||
                            hideDialogueForPortrait,
                        effectLevel: prefs.effectLevel,
                        ambientEffectOverride: effectOverride,
                        enableBreathing: prefs.portraitBreathing,
                        parallax: parallax,
                      ),
                    );
                  },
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
                                (desktopLiveDragResizingNotifier.value ||
                                    _draggingInspectorWidth))) ...[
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
                                  child: Consumer(
                                    builder: (context, voiceRef, _) {
                                      final voiceState = voiceRef.watch(
                                        characterVoiceProvider,
                                      );
                                      return _DesktopPortraitTheaterWing(
                                    character: stagePortraitChar,
                                    allCharacters: allCharacters,
                                    latestStatus: latestStatus,
                                    showAffinity: session.enableAffinity,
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
                                  );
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
                                child: Builder(
                                  builder: (stageCtx) {
                                    final stageOpacity = hideDialogueForPortrait
                                        ? 0.0
                                        : prefs.chatStageOpacity.clamp(0.0, 1.0);
                                    final isPureTransparentStage =
                                        stageOpacity <= 0.02;
                                    final effectiveBlur =
                                        (isPureTransparentStage ||
                                                prefs.glassBlur <= 0.5)
                                            ? 0.0
                                            : (_crystalBackdropMode
                                                ? (prefs.glassBlur *
                                                        0.38 *
                                                        stageOpacity)
                                                    .clamp(0.0, 10.0)
                                                : (prefs.glassBlur *
                                                        0.85 *
                                                        stageOpacity)
                                                    .clamp(0.0, 20.0));
                                    final effectiveBgAlpha =
                                        isPureTransparentStage
                                            ? 0.0
                                            : (stageOpacity *
                                                    (_crystalBackdropMode
                                                        ? (tokens.isDark
                                                            ? 0.62
                                                            : 0.72)
                                                        : (tokens.isDark
                                                            ? 0.88
                                                            : 0.94)))
                                                .clamp(0.0, 0.94);
                                    return GlassSurface(
                                      key: const Key(
                                        'desktop_chat_stage_surface',
                                      ),
                                      enableBlur: effectiveBlur > 0.5,
                                      blur: effectiveBlur,
                                      color: isPureTransparentStage
                                          ? Colors.transparent
                                          : tokens.surfaceElevated
                                              .withOpacityCompat(
                                              effectiveBgAlpha,
                                            ),
                                      borderColor: isPureTransparentStage
                                          ? activeChar.accentColor
                                              .withOpacityCompat(0.18)
                                          : activeChar.accentColor
                                              .withOpacityCompat(
                                              _crystalBackdropMode
                                                  ? (tokens.isDark ? 0.36 : 0.30)
                                                  : (tokens.isDark ? 0.30 : 0.25),
                                            ),
                                      borderRadius: BorderRadius.circular(24),
                                      boxShadow: isPureTransparentStage
                                          ? const <BoxShadow>[]
                                          : [
                                              BoxShadow(
                                                color: Colors.black
                                                    .withOpacityCompat(
                                                  (tokens.isDark ? 0.28 : 0.08) *
                                                      stageOpacity,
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
                                        compactChrome: compactChrome,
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
                                        showRecentCompanionsStrip:
                                            _showRecentCompanionsStrip,
                                        onToggleRecentCompanionsStrip:
                                            allCharacters.length > 1
                                                ? () {
                                                    HapticFeedback
                                                        .selectionClick();
                                                    setState(() {
                                                      _showRecentCompanionsStrip =
                                                          !_showRecentCompanionsStrip;
                                                      _recentCompanionsStripPinned =
                                                          _showRecentCompanionsStrip;
                                                    });
                                                  }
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
                                          final next = switch (prefs.readingMode) {
                                            ReadingMode.immersive => ReadingMode.bubble,
                                            ReadingMode.bubble => ReadingMode.galgame,
                                            ReadingMode.galgame => ReadingMode.immersive,
                                          };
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
                                          characterId: activeChar.id,
                                          characterName: activeChar.name,
                                          userName:
                                              currentUser?.nickname ?? '旅人',
                                          messages: messages,
                                          bookmarkedIds: _bookmarkedIds,
                                          onJumpToMessage: (id) =>
                                              _jumpToMessageId(id, messages),
                                          onRemoveBookmark: _toggleBookmark,
                                          onForkFromBookmark: (id, floor) =>
                                              openWorldlineTree(
                                            forkMessageId: id,
                                            forkFloor: floor,
                                          ),
                                          onOpenQuotePoster: (msg) => unawaited(
                                            showQuotePosterSheet(
                                              context,
                                              characterName: msg.speakerName
                                                          ?.trim()
                                                          .isNotEmpty ==
                                                      true
                                                  ? msg.speakerName!
                                                  : activeChar.name,
                                              characterTitle: activeChar.title,
                                              quoteText: msg.content,
                                              accentColor:
                                                  activeChar.accentColor,
                                              portraitUrl:
                                                  activeChar.portraitAssetOrUrl,
                                              status:
                                                  msg.statusData ?? latestStatus,
                                            ),
                                          ),
                                        ),
                                        onOpenCheckpoints: () =>
                                            showChatCheckpointsDialog(
                                          context: context,
                                          characterName: activeChar.name,
                                          controller: controller,
                                        ),
                                        onOpenContextCompiler:
                                            openContextCompiler,
                                        onOpenStoryState: openStoryStateStudio,
                                        onOpenWorldlineTree: () =>
                                            openWorldlineTree(),
                                        onOpenGroupTheater: openGroupTheater,
                                        onOpenCompanionChat: () async {
                                          await ref
                                              .read(
                                                companionDirectoryProvider
                                                    .notifier,
                                              )
                                              .addFriend(activeChar);
                                          if (!context.mounted) return;
                                          context.push(
                                            '/companion/${activeChar.id}',
                                          );
                                        },
                                        onOpenPhonePeek: openPhonePeek,
                                        onOpenImpersonate: openImpersonateSheet,
                                        onStartNewChat: () =>
                                            unawaited(openStartNewChatDialog()),
                                        onOpenChronicle: () =>
                                            showSessionChronicleSheet(
                                          context,
                                          characterName: activeChar.name,
                                          accentColor: activeChar.accentColor,
                                          messages: messages,
                                          onJumpToMessage: (id) =>
                                              _jumpToMessageId(id, messages),
                                          onUseIllustrationAsBackground:
                                              handleUseIllustrationAsBackground,
                                          onGenerateLatestIllustration: () {
                                            final latestAssistant = messages
                                                .cast<ChatMessage?>()
                                                .lastWhere(
                                                  (m) =>
                                                      m?.role ==
                                                          MessageRole
                                                              .assistant &&
                                                      (m?.content
                                                              .trim()
                                                              .isNotEmpty ??
                                                          false),
                                                  orElse: () => null,
                                                );
                                            if (latestAssistant != null) {
                                              unawaited(
                                                triggerIllustrationForMessage(
                                                  latestAssistant,
                                                ),
                                              );
                                            }
                                          },
                                        ),
                                        onOpenGiftDrawer: () =>
                                            showTavernGiftSheet(
                                          context,
                                          characterName: activeChar.name,
                                          accentColor: activeChar.accentColor,
                                          onFillInput: (snippet) {
                                            _externalInputSeed.value = snippet;
                                          },
                                          onSendDirectly: (snippet) {
                                            if (!session.isGenerating) {
                                              unawaited(
                                                controller
                                                    .sendUserMessage(snippet),
                                              );
                                            }
                                          },
                                        ),
                                        onOpenCardStatusHud: () async {
                                          CardStatusBundle? bundle =
                                              _cardStatusBundle;
                                          final cid =
                                              (session.remoteChatId ?? '').trim();
                                          if (bundle == null && cid.isNotEmpty) {
                                            bundle =
                                                await fetchChatCardStatus(cid);
                                            if (mounted && bundle != null) {
                                              setState(() =>
                                                  _cardStatusBundle = bundle);
                                            }
                                          }
                                          if (!context.mounted) return;
                                          final resolved = bundle ??
                                              CardStatusBundle(
                                                chatId: cid,
                                                characterId: activeChar.id,
                                                characterName: activeChar.name,
                                                worldbookCount:
                                                    activeChar.lorebookCount,
                                              );
                                          await showCardStatusHudDialog(
                                            context: context,
                                            initialBundle: resolved,
                                            accentColor: activeChar.accentColor,
                                            userName:
                                                currentUser?.nickname ?? '旅人',
                                            onBundleUpdated: (updated) {
                                              if (mounted) {
                                                setState(() =>
                                                    _cardStatusBundle = updated);
                                              }
                                            },
                                            onSlashCommand: (cmd) =>
                                                dispatchPluginSandboxSlashCommand(
                                              cmd,
                                              isGenerating: session.isGenerating,
                                              onSend: (text) async {
                                                final ok = await controller
                                                    .sendUserMessage(text);
                                                if (ok) {
                                                  _scrollAnchor
                                                      .scrollOnSendIfFollowing();
                                                }
                                                return ok;
                                              },
                                              onSetInput: (text) =>
                                                  _externalInputSeed.value =
                                                      text,
                                              onEcho: (text) {
                                                if (!context.mounted) return;
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                  SnackBar(content: Text(text)),
                                                );
                                              },
                                              onContinue:
                                                  continueLatestAssistant,
                                              onStartNewChat: () => unawaited(
                                                openStartNewChatDialog(),
                                              ),
                                              onRegenerate: controller
                                                  .regenerateLastAssistantMessage,
                                            ),
                                          );
                                        },
                                        onOpenMemoryVault:
                                            session.remoteChatId == null
                                                ? null
                                                : () async {
                                                    final changed =
                                                        await showMemoryVaultSheet(
                                                      context,
                                                      chatId: session
                                                          .remoteChatId!,
                                                      characterName:
                                                          activeChar.name,
                                                      accentColor: activeChar
                                                          .accentColor,
                                                    );
                                                    if (changed &&
                                                        context.mounted) {
                                                      await controller
                                                          .refreshRemoteSession();
                                                    }
                                                  },
                                        onOpenRegexWorkshop: () =>
                                            showRegexWorkshopDialog(
                                          context: context,
                                          characterId: activeChar.id,
                                          characterName: activeChar.name,
                                          userName:
                                              currentUser?.nickname ?? '旅人',
                                          accentColor: activeChar.accentColor,
                                        ),
                                        onImportJsonl: () =>
                                            unawaited(openImportJsonlDialog()),
                                        onExportNovel: () =>
                                            showChatNovelExportDialog(
                                          context: context,
                                          characterName: activeChar.name,
                                          userName:
                                              currentUser?.nickname ?? '旅人',
                                          messages: messages,
                                          totalMessages: session.totalMessages,
                                          onLoadFullExport: ({
                                            String? worldlineId,
                                          }) =>
                                              controller
                                                  .fetchAllMessagesForExport(
                                            worldlineId: worldlineId,
                                          ),
                                        ),
                                        onExportPngCard: () async {
                                          try {
                                            final saved =
                                                await CharacterCardPngExporter
                                                    .exportCharacterCardPng(
                                              activeChar,
                                            );
                                            if (context.mounted && saved != null) {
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
                                            if (context.mounted) {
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

                              // 桌面端「最近活跃旅伴」速切胶囊条（默认平时隐藏；矮横屏或软键盘弹起时自动临时收起，键盘收起后无缝恢复）
                              if (allCharacters.length > 1)
                                AnimatedSize(
                                  duration: desktopResizingNotifier.value
                                      ? Duration.zero
                                      : const Duration(milliseconds: 180),
                                  curve: Curves.easeOutCubic,
                                  alignment: Alignment.topCenter,
                                  child: (_showRecentCompanionsStrip &&
                                          !compactChrome)
                                      ? _DesktopRecentCompanionsStrip(
                                          activeCharacterId: activeChar.id,
                                          allCharacters: allCharacters,
                                          recentIds:
                                              desktopPrefs.recentCharacterIds,
                                          pinnedIds:
                                              desktopPrefs.pinnedCharacterIds,
                                          onSelectCharacter: (id) {
                                            if (id == activeChar.id) return;
                                            desktopPrefsCtrl
                                                .recordRecentCharacter(id);
                                            context.go('/chat/$id');
                                          },
                                          onCollapse: () {
                                            HapticFeedback.selectionClick();
                                            setState(() {
                                              _showRecentCompanionsStrip =
                                                  false;
                                              _recentCompanionsStripPinned =
                                                  false;
                                            });
                                          },
                                        )
                                      : const SizedBox.shrink(),
                                ),

                              // 多角色群聊席位与导演轮流发言控制条（开启群聊时自动浮现，矮屏/弹软键盘时自动紧凑显示）
                              if (session.groupConfig.isGroupActive)
                                GroupTheaterSeatStrip(
                                  config: session.groupConfig,
                                  selectedMentionIds: _selectedGroupMentionIds,
                                  accentColor: activeChar.accentColor,
                                  isGenerating: session.isGenerating,
                                  compact: compactChrome,
                                  onToggleMention: (charId) {
                                    setState(() {
                                      if (!_selectedGroupMentionIds
                                          .remove(charId)) {
                                        _selectedGroupMentionIds.add(charId);
                                      }
                                    });
                                  },
                                  onOpenGroupSettings: openGroupTheater,
                                  onTriggerDirectorTurn: () {
                                    final mentions =
                                        _selectedGroupMentionIds.toList();
                                    setState(_selectedGroupMentionIds.clear);
                                    unawaited(
                                      controller.sendGroupTurn(
                                        mentionedCharacterIds: mentions,
                                      ),
                                    );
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

                              // 中部对话流（静谧赏画生成期间自动隐去文字展现 16:9 剧场大背景，成文后优雅浮现）
                              Expanded(
                                child: RepaintBoundary(
                                  child: Stack(
                                    children: [
                                      AnimatedOpacity(
                                        key: const Key(
                                          'desktop_chat_messages_visibility_layer',
                                        ),
                                        opacity:
                                            hideDialogueForPortrait ? 0.0 : 1.0,
                                        duration:
                                            const Duration(milliseconds: 360),
                                        curve: Curves.easeInOutCubic,
                                        child: IgnorePointer(
                                          ignoring: hideDialogueForPortrait,
                                          child: GestureDetector(
                                            onTap: () =>
                                                FocusScope.of(context).unfocus(),
                                            child: prefs.readingMode ==
                                                    ReadingMode.galgame
                                                ? Consumer(
                                                    builder: (context, imgRef, _) {
                                                      final imgGenState = imgRef.watch(
                                                        imageGenControllerProvider,
                                                      );
                                                      final galLatestId =
                                                          latestAssistantId ?? '';
                                                      return GalgameTheaterStage(
                                                        character: activeChar,
                                                        messages: messages,
                                                        isGenerating:
                                                            session.isGenerating,
                                                        streamingPatchListenable:
                                                            controller
                                                                .streamingPatchNotifier,
                                                        onSelectChoice:
                                                            (choiceText) {
                                                          unawaited(
                                                            controller
                                                                .sendUserMessage(
                                                              choiceText,
                                                            ),
                                                          );
                                                        },
                                                        onSpeakLatest: (latestMsg) {
                                                          voiceCtrl
                                                              .toggleSpeakMessage(
                                                            messageId: latestMsg.id,
                                                            rawText:
                                                                latestMsg.content,
                                                            character:
                                                                resolveVoiceCharacterFor(
                                                              latestMsg,
                                                            ),
                                                          );
                                                        },
                                                        onSwitchBranch:
                                                            (latestMsg, delta) =>
                                                                controller
                                                                    .swipeBranch(
                                                          latestMsg.id,
                                                          delta,
                                                        ),
                                                        onRegenerate: controller
                                                            .regenerateLastAssistantMessage,
                                                        onCreatePolaroid:
                                                            (latestMsg) async {
                                                          final saved =
                                                              await showCreatePolaroidSheet(
                                                            context,
                                                            characterId:
                                                                activeChar.id,
                                                            characterName: latestMsg
                                                                        .speakerName
                                                                        ?.trim()
                                                                        .isNotEmpty ==
                                                                    true
                                                                ? latestMsg
                                                                    .speakerName!
                                                                : activeChar.name,
                                                            accentColor: activeChar
                                                                .accentColor,
                                                            portraitUrl: activeChar
                                                                    .portraitAssetOrUrl ??
                                                                '',
                                                            initialQuote:
                                                                latestMsg.content,
                                                            source: 'tavern',
                                                          );
                                                          if (saved != null &&
                                                              context.mounted) {
                                                            ScaffoldMessenger.of(
                                                              context,
                                                            )
                                                              ..hideCurrentSnackBar()
                                                              ..showSnackBar(
                                                                SnackBar(
                                                                  duration:
                                                                      const Duration(
                                                                    seconds: 4,
                                                                  ),
                                                                  persist: false,
                                                                  content:
                                                                      const Text(
                                                                    '📸 已冲印并收入羁绊拍立得相册！',
                                                                  ),
                                                                  action:
                                                                      SnackBarAction(
                                                                    label: '去看看',
                                                                    onPressed: () =>
                                                                        context
                                                                            .push(
                                                                      '/memories',
                                                                    ),
                                                                  ),
                                                                ),
                                                              );
                                                          }
                                                        },
                                                        onCreateQuotePoster:
                                                            (latestMsg) =>
                                                                unawaited(
                                                          showQuotePosterSheet(
                                                            context,
                                                            characterName: latestMsg
                                                                        .speakerName
                                                                        ?.trim()
                                                                        .isNotEmpty ==
                                                                    true
                                                                ? latestMsg
                                                                    .speakerName!
                                                                : activeChar.name,
                                                            characterTitle:
                                                                activeChar.title,
                                                            quoteText:
                                                                latestMsg.content,
                                                            accentColor: activeChar
                                                                .accentColor,
                                                            portraitUrl: activeChar
                                                                .portraitAssetOrUrl,
                                                            status: latestMsg
                                                                    .statusData ??
                                                                latestStatus,
                                                          ),
                                                        ),
                                                        onGenerateIllustration:
                                                            (latestMsg) =>
                                                                unawaited(
                                                          triggerIllustrationForMessage(
                                                            latestMsg,
                                                          ),
                                                        ),
                                                        isGeneratingIllustration:
                                                            galLatestId.isNotEmpty &&
                                                                imgGenState
                                                                    .isGeneratingForMessage(
                                                                  galLatestId,
                                                                ),
                                                        illustrationStageText:
                                                            galLatestId.isNotEmpty
                                                                ? imgGenState
                                                                    .stageTextForMessage(
                                                                      galLatestId,
                                                                    )
                                                                : '',
                                                        illustrationError:
                                                            galLatestId.isNotEmpty
                                                                ? imgGenState
                                                                    .errorForMessage(
                                                                      galLatestId,
                                                                    )
                                                                : null,
                                                        onRetryIllustrationDirect:
                                                            (latestMsg) =>
                                                                unawaited(
                                                          triggerIllustrationForMessage(
                                                            latestMsg,
                                                            forceDirect: true,
                                                          ),
                                                        ),
                                                        onEditPromptRetryIllustration:
                                                            (latestMsg) =>
                                                                unawaited(
                                                          triggerIllustrationForMessage(
                                                            latestMsg,
                                                            forceOpenComposer:
                                                                true,
                                                          ),
                                                        ),
                                                        onDismissIllustrationError:
                                                            (latestMsg) => ref
                                                                .read(
                                                                  imageGenControllerProvider
                                                                      .notifier,
                                                                )
                                                                .clearFailureForMessage(
                                                                  latestMsg.id,
                                                                ),
                                                        onContinueLatest:
                                                            (latestMsg) =>
                                                                unawaited(
                                                          continueMessageWithUndo(
                                                            latestMsg,
                                                          ),
                                                        ),
                                                      );
                                                    },
                                                  )
                                                : ListView.builder(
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
                                            child: Material(
                                              color: tokens.surfaceElevated
                                                  .withOpacityCompat(0.90),
                                              shape: StadiumBorder(
                                                side: BorderSide(
                                                  color: tokens.glassBorder,
                                                ),
                                              ),
                                              clipBehavior: Clip.antiAlias,
                                              child: InkWell(
                                                onTap: session.isLoadingMore
                                                    ? null
                                                    : () => _scrollAnchor
                                                        .preserveOffsetWhileLoadingOlder(
                                                          controller
                                                              .loadOlderMessages,
                                                        ),
                                                child: Padding(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 14,
                                                    vertical: 7,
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
                                      return KeyedSubtree(
                                        key: _scrollAnchor
                                            .keyForMessage(msg.id),
                                        child: CinematicMessageReveal(
                                          key: ValueKey(
                                            'desktop_reveal_${msg.id}_${msg.id == _justRevealedMessageId ? _revealNonce : 0}',
                                          ),
                                          animate:
                                              prefs.cinematicRevealGeneration &&
                                                  msg.id ==
                                                      _justRevealedMessageId &&
                                                  !msg.isStreaming,
                                          child: Consumer(
                                            builder: (context, voiceRef, _) {
                                              final voiceState = voiceRef.watch(
                                                characterVoiceProvider,
                                              );
                                              final imgGenState = voiceRef.watch(
                                                imageGenControllerProvider,
                                              );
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
                                        showAffinity: session.enableAffinity,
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
                                                    MessageRole.assistant &&
                                                !msg.isErrorPlaceholder
                                            ? () => voiceCtrl.toggleSpeakMessage(
                                                  messageId: msg.id,
                                                  rawText: msg.content,
                                                  character:
                                                      resolveVoiceCharacterFor(
                                                    msg,
                                                  ),
                                                )
                                            : null,
                                        onPeekInnerThought: msg.role ==
                                                    MessageRole.assistant &&
                                                !msg.isErrorPlaceholder
                                            ? () => showInnerThoughtSheet(
                                                  context,
                                                  characterId: activeChar.id,
                                                  characterName: msg.speakerName
                                                              ?.trim()
                                                              .isNotEmpty ==
                                                          true
                                                      ? msg.speakerName!
                                                      : activeChar.name,
                                                  accentColor:
                                                      activeChar.accentColor,
                                                  portraitUrl: activeChar
                                                      .portraitAssetOrUrl,
                                                  messageContent: msg.content,
                                                  source: 'tavern',
                                                )
                                            : null,
                                        onCreatePolaroid: msg.content
                                                    .trim()
                                                    .isNotEmpty &&
                                                !msg.isErrorPlaceholder
                                            ? () async {
                                                final saved =
                                                    await showCreatePolaroidSheet(
                                                  context,
                                                  characterId: activeChar.id,
                                                  characterName: msg.speakerName
                                                              ?.trim()
                                                              .isNotEmpty ==
                                                          true
                                                      ? msg.speakerName!
                                                      : activeChar.name,
                                                  accentColor:
                                                      activeChar.accentColor,
                                                  portraitUrl: activeChar
                                                          .portraitAssetOrUrl ??
                                                      '',
                                                  initialQuote: msg.content,
                                                  source: 'tavern',
                                                );
                                                if (saved != null &&
                                                    context.mounted) {
                                                  ScaffoldMessenger.of(context)
                                                    ..hideCurrentSnackBar()
                                                    ..showSnackBar(
                                                      SnackBar(
                                                        duration:
                                                            const Duration(
                                                          seconds: 4,
                                                        ),
                                                        persist: false,
                                                        content: const Text(
                                                          '📸 已冲印并收入羁绊拍立得相册！',
                                                        ),
                                                        action: SnackBarAction(
                                                          label: '去看看',
                                                          onPressed: () =>
                                                              context.push(
                                                            '/memories',
                                                          ),
                                                        ),
                                                      ),
                                                    );
                                                }
                                              }
                                            : null,
                                        onCreateQuotePoster:
                                            msg.content.trim().isNotEmpty &&
                                                    !msg.isErrorPlaceholder
                                                ? () => unawaited(
                                                      showQuotePosterSheet(
                                                        context,
                                                        characterName: msg
                                                                    .speakerName
                                                                    ?.trim()
                                                                    .isNotEmpty ==
                                                                true
                                                            ? msg.speakerName!
                                                            : activeChar.name,
                                                        characterTitle:
                                                            activeChar.title,
                                                        quoteText: msg.content,
                                                        accentColor: activeChar
                                                            .accentColor,
                                                        portraitUrl: activeChar
                                                            .portraitAssetOrUrl,
                                                        status: msg.statusData ??
                                                            latestStatus,
                                                      ),
                                                    )
                                                : null,
                                        onGenerateIllustration:
                                            msg.role == MessageRole.assistant &&
                                                    !msg.isErrorPlaceholder &&
                                                    msg.content.trim().isNotEmpty
                                                ? () => unawaited(
                                                      triggerIllustrationForMessage(
                                                        msg,
                                                      ),
                                                    )
                                                : null,
                                        onContinueMessage:
                                            msg.role == MessageRole.assistant &&
                                                    !msg.isErrorPlaceholder &&
                                                    !msg.isStreaming &&
                                                    !msg.isVoice &&
                                                    msg.content.trim().isNotEmpty
                                                ? () => unawaited(
                                                      continueMessageWithUndo(
                                                        msg,
                                                      ),
                                                    )
                                                : null,
                                        onSelectPresetChoice:
                                            msg.role == MessageRole.assistant &&
                                                    !msg.isErrorPlaceholder
                                                ? (choiceText) {
                                                    if (!session.isGenerating) {
                                                      unawaited(
                                                        controller
                                                            .sendUserMessage(
                                                          choiceText,
                                                        )
                                                            .then((ok) {
                                                          if (ok) {
                                                            _scrollAnchor
                                                                .scrollOnSendIfFollowing();
                                                          }
                                                        }),
                                                      );
                                                    }
                                                  }
                                                : null,
                                        onFillPresetChoice:
                                            msg.role == MessageRole.assistant &&
                                                    !msg.isErrorPlaceholder
                                                ? (choiceText) {
                                                    _externalInputSeed.value =
                                                        null;
                                                    _externalInputSeed.value =
                                                        choiceText;
                                                  }
                                                : null,
                                        isGeneratingIllustration: imgGenState
                                            .isGeneratingForMessage(msg.id),
                                        illustrationStageText: imgGenState
                                            .stageTextForMessage(msg.id),
                                        illustrationError: imgGenState
                                            .errorForMessage(msg.id),
                                        onRetryIllustrationDirect:
                                            msg.role == MessageRole.assistant &&
                                                    !msg.isErrorPlaceholder &&
                                                    msg.content
                                                        .trim()
                                                        .isNotEmpty
                                                ? () => unawaited(
                                                      triggerIllustrationForMessage(
                                                        msg,
                                                        forceDirect: true,
                                                      ),
                                                    )
                                                : null,
                                        onEditPromptRetryIllustration:
                                            msg.role == MessageRole.assistant &&
                                                    !msg.isErrorPlaceholder &&
                                                    msg.content
                                                        .trim()
                                                        .isNotEmpty
                                                ? () => unawaited(
                                                      triggerIllustrationForMessage(
                                                        msg,
                                                        forceOpenComposer: true,
                                                      ),
                                                    )
                                                : null,
                                        onDismissIllustrationError: () => ref
                                            .read(
                                              imageGenControllerProvider
                                                  .notifier,
                                            )
                                            .clearFailureForMessage(msg.id),
                                        onRegenerateIllustration: (item) =>
                                            unawaited(
                                          triggerIllustrationForMessage(
                                            msg,
                                            forceOpenComposer: true,
                                            initialPrompt: item.prompt,
                                            initialNegative:
                                                item.negativePrompt,
                                          ),
                                        ),
                                        onUseIllustrationAsBackground:
                                            handleUseIllustrationAsBackground,
                                        onDeleteIllustration: (item) =>
                                            unawaited(
                                          handleDeleteIllustration(msg, item),
                                        ),
                                        isVoiceLoading: voiceState
                                            .isSynthesizingMessage(msg.id),
                                        isVoicePlaying: voiceState
                                            .isPlayingMessage(msg.id),
                                        voiceEmotionLabel: voiceState
                                                .isPlayingMessage(msg.id)
                                            ? voiceState.emotionLabel
                                            : '',
                                        streamingPatchListenable:
                                            (msg.isStreaming &&
                                                    !hideDialogueForPortrait)
                                                ? controller
                                                    .streamingPatchNotifier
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
                                        onForkWorldline: () =>
                                            openWorldlineTree(
                                          forkMessageId: msg.id,
                                          forkFloor: msgIndex + 1,
                                        ),
                                        onOpenStoryState: openStoryStateStudio,
                                        onToggleCleanDraft: (restore) =>
                                            controller.toggleMessageCleanDraft(
                                          msg.id,
                                          restore: restore,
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
                                      );
                                    },
                                  ),
                                ),
                                        ),
                                      ),
                                      if (hideDialogueForPortrait)
                                        CinematicGeneratingOverlay(
                                          characterName: activeChar.name,
                                          accentColor: activeChar.accentColor,
                                          subtitle:
                                              '正在织就剧场华章 · 静赏 16:9 剧场立绘',
                                          onPeekMessages: () => setState(
                                            () => _peekDuringGeneration = true,
                                          ),
                                          onStop: controller.stopGeneration,
                                        ),
                                      if (!hideDialogueForPortrait &&
                                          prefs.readingMode !=
                                              ReadingMode.galgame &&
                                          _scrollAnchor.showScrollToBottom)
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
                                                          : _scrollAnchor
                                                                      .unreadWhileAway >
                                                                  0
                                                              ? '新消息 ${_scrollAnchor.unreadWhileAway} 条 · 回到底部'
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
                                      // 好感跳动 +♥ 飘字与羁绊里程碑浮层（悬浮在剧场顶部，不挤压立绘铭牌、折叠左翼仍可见；关闭好感度系统时隐藏）
                                      if (!hideDialogueForPortrait &&
                                          session.enableAffinity)
                                        Positioned(
                                          top: 10,
                                          left: 12,
                                          right: 12,
                                          child: Align(
                                            alignment: Alignment.topCenter,
                                            child: AffectionDeltaOverlay(
                                              characterId: activeChar.id,
                                              characterName: activeChar.name,
                                              affinity: latestStatus?.affinity,
                                              accentColor:
                                                  activeChar.accentColor,
                                              onSnapMilestonePolaroid:
                                                  messages.isNotEmpty
                                                      ? () async {
                                                          final target =
                                                              messages.last;
                                                          final saved =
                                                              await showCreatePolaroidSheet(
                                                            context,
                                                            characterId:
                                                                activeChar.id,
                                                            characterName:
                                                                activeChar.name,
                                                            accentColor:
                                                                activeChar
                                                                    .accentColor,
                                                            portraitUrl: activeChar
                                                                    .portraitAssetOrUrl ??
                                                                '',
                                                            initialQuote:
                                                                target.content,
                                                            source: 'tavern',
                                                          );
                                                          if (saved != null &&
                                                              context.mounted) {
                                                            ScaffoldMessenger
                                                                    .of(context)
                                                                .showSnackBar(
                                                              const SnackBar(
                                                                content: Text(
                                                                  '📸 已冲印并收入羁绊拍立得相册！',
                                                                ),
                                                              ),
                                                            );
                                                          }
                                                        }
                                                      : null,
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

                              // 角色卡自带状态栏 / MVU / 脚本快捷胶囊条（仅自带扩展或状态栏的角色卡显示，可一键收起）
                              if (_cardStatusBundle != null &&
                                  _cardStatusBundle!.hasCardHud)
                                CardStatusQuickBar(
                                  bundle: _cardStatusBundle!,
                                  accentColor: activeChar.accentColor,
                                  collapsed: _cardHudCollapsed,
                                  onToggleCollapsed: () => setState(
                                    () =>
                                        _cardHudCollapsed = !_cardHudCollapsed,
                                  ),
                                  onOpenStatusPanel: () => unawaited(
                                    showCardStatusHudDialog(
                                      context: context,
                                      initialBundle: _cardStatusBundle!,
                                      accentColor: activeChar.accentColor,
                                      userName: currentUser?.nickname ?? '旅人',
                                      onBundleUpdated: (updated) {
                                        if (mounted) {
                                          setState(() =>
                                              _cardStatusBundle = updated);
                                        }
                                      },
                                      onSlashCommand: (cmd) =>
                                          dispatchPluginSandboxSlashCommand(
                                        cmd,
                                        isGenerating: session.isGenerating,
                                        onSend: (text) async {
                                          final ok = await controller
                                              .sendUserMessage(text);
                                          if (ok) {
                                            _scrollAnchor
                                                .scrollOnSendIfFollowing();
                                          }
                                          return ok;
                                        },
                                        onSetInput: (text) =>
                                            _externalInputSeed.value = text,
                                        onEcho: (text) {
                                          if (!context.mounted) return;
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            SnackBar(content: Text(text)),
                                          );
                                        },
                                        onContinue: continueLatestAssistant,
                                        onStartNewChat: () => unawaited(
                                          openStartNewChatDialog(),
                                        ),
                                        onRegenerate: controller
                                            .regenerateLastAssistantMessage,
                                      ),
                                    ),
                                  ),
                                  onOpenScriptButton: (btn) => unawaited(
                                    showCardStatusHudDialog(
                                      context: context,
                                      initialBundle: _cardStatusBundle!,
                                      accentColor: activeChar.accentColor,
                                      userName: currentUser?.nickname ?? '旅人',
                                      initialTabIndex: 1,
                                      initialScriptId: btn.scriptId,
                                      initialButtonName: btn.name,
                                      onBundleUpdated: (updated) {
                                        if (mounted) {
                                          setState(() =>
                                              _cardStatusBundle = updated);
                                        }
                                      },
                                      onSlashCommand: (cmd) =>
                                          dispatchPluginSandboxSlashCommand(
                                        cmd,
                                        isGenerating: session.isGenerating,
                                        onSend: (text) async {
                                          final ok = await controller
                                              .sendUserMessage(text);
                                          if (ok) {
                                            _scrollAnchor
                                                .scrollOnSendIfFollowing();
                                          }
                                          return ok;
                                        },
                                        onSetInput: (text) =>
                                            _externalInputSeed.value = text,
                                        onEcho: (text) {
                                          if (!context.mounted) return;
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            SnackBar(content: Text(text)),
                                          );
                                        },
                                        onContinue: continueLatestAssistant,
                                        onStartNewChat: () => unawaited(
                                          openStartNewChatDialog(),
                                        ),
                                        onRegenerate: controller
                                            .regenerateLastAssistantMessage,
                                      ),
                                    ),
                                  ),
                                ),

                              // 底部创作输入台（支持 Enter 发送 / Shift+Enter 换行 + 会话级草稿防丢 + 语音 + 秘密纸条/防复读/破冰/氛围声）
                              ValueListenableBuilder<AmbientSoundState>(
                                valueListenable: AmbientSoundController.instance,
                                builder: (context, ambientState, _) {
                                  final latestAssistantText = () {
                                    for (var i = messages.length - 1;
                                        i >= 0;
                                        i--) {
                                      if (messages[i].role ==
                                              MessageRole.assistant &&
                                          messages[i]
                                              .content
                                              .trim()
                                              .isNotEmpty) {
                                        return messages[i].content;
                                      }
                                    }
                                    return '';
                                  }();
                                  final detectedScene =
                                      SceneAmbientDetector.detect(
                                    latestText: latestAssistantText,
                                    status: latestStatus,
                                  );
                                  final clicheWarningCount =
                                      ClicheRadarAnalyzer.analyze(messages)
                                          .where((h) => h.count >= 3)
                                          .length;
                                  final ambientBadgeText = ambientState.isPlaying
                                      ? '${ambientState.track.emoji} ${ambientState.track.label}'
                                      : (ambientState.autoSceneWeather &&
                                              detectedScene != null
                                          ? '${detectedScene.emoji} ${detectedScene.label}'
                                          : null);
                                  return ChatInputBar(
                                draftKey:
                                    '${currentUser?.id ?? 'guest'}::${activeChar.id}${session.remoteChatId != null ? '::${session.remoteChatId}' : ''}',
                                characterId: activeChar.id,
                                characterName: activeChar.name,
                                recentContext:
                                    messages.isNotEmpty ? messages.last.content : '',
                                onFetchSuggestions:
                                    controller.fetchReplySuggestions,
                                costEstimateListenable:
                                    controller.costEstimateNotifier,
                                onDraftChanged:
                                    controller.scheduleCostEstimate,
                                directorWhisper: session.directorWhisper,
                                onDirectorWhisperChanged:
                                    controller.setDirectorWhisper,
                                bannedPhraseCount: session.bannedPhrases.length,
                                clicheWarningCount: clicheWarningCount,
                                onOpenClicheRadar: () => showClicheRadarSheet(
                                  context,
                                  characterName: activeChar.name,
                                  accentColor: activeChar.accentColor,
                                  messages: messages,
                                  activeBannedPhrases: session.bannedPhrases,
                                  onUpdateBannedPhrases:
                                      controller.setBannedPhrases,
                                ),
                                onOpenAmbientStage: () => showAmbientStageSheet(
                                  context,
                                  accentColor: activeChar.accentColor,
                                  detectedScene: detectedScene,
                                ),
                                onOpenChronicle: () => showSessionChronicleSheet(
                                  context,
                                  characterName: activeChar.name,
                                  accentColor: activeChar.accentColor,
                                  messages: messages,
                                  onJumpToMessage: (id) =>
                                      _jumpToMessageId(id, messages),
                                  onUseIllustrationAsBackground:
                                      handleUseIllustrationAsBackground,
                                  onGenerateLatestIllustration: () {
                                    final latestAssistant = messages
                                        .cast<ChatMessage?>()
                                        .lastWhere(
                                          (m) =>
                                              m?.role == MessageRole.assistant &&
                                              (m?.content.trim().isNotEmpty ??
                                                  false),
                                          orElse: () => null,
                                        );
                                    if (latestAssistant != null) {
                                      unawaited(
                                        triggerIllustrationForMessage(
                                          latestAssistant,
                                        ),
                                      );
                                    }
                                  },
                                ),
                                onTriggerLatestIllustration: () {
                                  final latestAssistant = messages
                                      .cast<ChatMessage?>()
                                      .lastWhere(
                                        (m) =>
                                            m?.role == MessageRole.assistant &&
                                            (m?.content.trim().isNotEmpty ??
                                                false),
                                        orElse: () => null,
                                      );
                                  if (latestAssistant != null) {
                                    unawaited(
                                      triggerIllustrationForMessage(
                                        latestAssistant,
                                      ),
                                    );
                                  }
                                },
                                onOpenPhonePeek: openPhonePeek,
                                onOpenImpersonate: openImpersonateSheet,
                                onOpenPlugins: () => context.push(
                                  '/plugins?characterId=${activeChar.id}',
                                ),
                                pluginSlashCommands: ref
                                    .watch(pluginCenterProvider)
                                    .slashCommands,
                                onContinueLatest: continueLatestAssistant,
                                onStartNewChat: () =>
                                    unawaited(openStartNewChatDialog()),
                                externalInputSeed: _externalInputSeed,
                                ambientBadgeText: ambientBadgeText,
                                isGenerating: session.isGenerating,
                                accentColor: activeChar.accentColor,
                                blur: prefs.glassBlur,
                                onSend: (text) async {
                                  final mentions =
                                      _selectedGroupMentionIds.toList();
                                  final ok = await controller.sendUserMessage(
                                    text,
                                    mentionedCharacterIds: mentions,
                                  );
                                  if (ok) {
                                    if (_selectedGroupMentionIds.isNotEmpty &&
                                        mounted) {
                                      setState(_selectedGroupMentionIds.clear);
                                    }
                                    _scrollAnchor.scrollOnSendIfFollowing();
                                  }
                                  return ok;
                                },
                                onSendVoice: (sec, path) {
                                  unawaited(
                                    controller
                                        .sendVoiceMessage(
                                          durationSec: sec,
                                          filePath: path,
                                        )
                                        .then((ok) {
                                      if (ok) {
                                        _scrollAnchor.scrollOnSendIfFollowing();
                                      }
                                    }),
                                  );
                                },
                                onStop: controller.stopGeneration,
                              );
                                },
                              ),
                            ],
                          ),
                        );
                                  },
                                ),
                        ),
                      ),
                    ),
                  ),

                  // 右翼可自由拉伸分割手柄：向左拉宽适配阿卡狄亚三栏 / NDE / Aphrodite 等不同插件面板，双击恢复默认宽度
                  if (showInspector)
                    DesktopResizableSplitHandle(
                      key: const Key('desktop_inspector_split_handle'),
                      accentColor: activeChar.accentColor,
                      secondaryColor: tokens.secondaryAccent,
                      tooltip: '左右拖动拉伸右侧工具栏 / 插件面板宽度（双击恢复默认）',
                      onDragStart: () {
                        _animateInspectorTransition = false;
                        setState(() => _draggingInspectorWidth = true);
                      },
                      onDragDelta: (dx) {
                        setState(() {
                          final currentBase = (dockIsStatusMode
                                  ? _customInspectorStatusWidth
                                  : _customInspectorToolsWidth) ??
                              rightInspectorPanelWidth;
                          final next = (currentBase - dx)
                              .clamp(minInspectorWidth, maxInspectorWidth);
                          if (dockIsStatusMode) {
                            _customInspectorStatusWidth = next;
                          } else {
                            _customInspectorToolsWidth = next;
                          }
                        });
                      },
                      onDragEnd: () {
                        if (!mounted) return;
                        setState(() => _draggingInspectorWidth = false);
                        final saved = dockIsStatusMode
                            ? _customInspectorStatusWidth
                            : _customInspectorToolsWidth;
                        unawaited(_saveInspectorWidth(dockIsStatusMode, saved));
                      },
                      onDoubleTapReset: () {
                        HapticFeedback.selectionClick();
                        _triggerInspectorAnimation();
                        setState(() {
                          if (dockIsStatusMode) {
                            _customInspectorStatusWidth = null;
                          } else {
                            _customInspectorToolsWidth = null;
                          }
                        });
                        unawaited(_saveInspectorWidth(dockIsStatusMode, null));
                      },
                    ),

                  // 右翼：常驻可折叠且可自由拖拽调宽的会话与状态栏控制台（拖拽时 1:1 零滞后跟手并防 WebView 抢事件）
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: showInspector ? 1.0 : 0.0),
                    duration: (_animateInspectorTransition &&
                            !_draggingInspectorWidth &&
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
                      child: AnimatedContainer(
                        duration: (_draggingInspectorWidth ||
                                desktopResizingNotifier.value)
                            ? Duration.zero
                            : const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        width: rightInspectorPanelWidth,
                        child: IgnorePointer(
                          ignoring: _draggingInspectorWidth && showInspector,
                          child: DesktopPrismaticRim(
                            primaryColor: tokens.accent,
                            secondaryColor: tokens.secondaryAccent,
                            borderRadius: BorderRadius.circular(24),
                            child: SessionControlDrawer(
                              character: activeChar,
                              live2dController: widget.live2dController,
                              embedded: true,
                              crystalTranslucent: _crystalBackdropMode,
                              onStartNewChat: () =>
                                  unawaited(openStartNewChatDialog()),
                              onOpenWorldlines: () => openWorldlineTree(),
                              cardStatusBundle: _cardStatusBundle,
                              onSlashCommand: handleDesktopSandboxSlash,
                              onRefreshCardStatus: () => unawaited(
                                _refreshCardStatus(
                                  session.remoteChatId,
                                  force: true,
                                ),
                              ),
                              onOpenFullCardStatus: () =>
                                  unawaited(openDesktopFullCardStatusHud()),
                              onCycleInspectorWidth: cycleInspectorWidthPreset,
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

          // 2.8. 第三方脚本可拖拽悬浮球与非模态脚本浮窗（不遮挡对话、输入框与右栏控制台）
          FloatingPluginOverlay(
            characterId: activeChar.id,
            chatRevision: session.completedAssistantNonce,
            activePresetId: session.presetId,
            topClearance: 68,
            bottomClearance: 178,
            rightClearance: showInspector
                ? (rightInspectorPanelWidth + 26.0)
                : 22,
            rightDockedPluginIds: rightDockedPluginIds,
            onSlashCommand: handleDesktopSandboxSlash,
            onChatMutated: () => unawaited(controller.refreshRemoteSession()),
            onPresetChanged: () {
              unawaited(ref.read(presetLibraryProvider.notifier).refresh());
              unawaited(controller.refreshRemoteSession());
            },
            onDockToRightSidebar: (plugin) {
              ref.read(rightDockSelectedSourceProvider.notifier).state =
                  'plugin:${plugin.id}';
              ref.read(rightDockModeProvider.notifier).state =
                  RightDockTabMode.status;
              if (useDrawerInspector) {
                _scaffoldKey.currentState?.openEndDrawer();
              } else {
                setState(() {
                  _cinemaFocusMode = false;
                  _manualInspectorOpen = true;
                });
                _triggerWingAnimation();
              }
            },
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

