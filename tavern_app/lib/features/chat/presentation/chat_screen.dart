import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/audio/ambient_sound_service.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/portrait_backdrop.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../characters/domain/portrait_media.dart';
import '../../companion/presentation/companion_controller.dart';
import '../../fun_modes/presentation/memories_and_achievements_screen.dart';
import '../../image_gen/domain/image_gen_models.dart';
import '../../image_gen/presentation/image_gen_controller.dart';
import '../../image_gen/presentation/image_gen_studio_widgets.dart';
import '../../play_modes/presentation/inner_thought_and_diary_sheets.dart';
import '../../plugins/presentation/plugin_controller.dart';
import '../../plugins/presentation/widgets/floating_plugin_overlay.dart';
import '../../presets/presentation/preset_controller.dart';
import '../../settings/presentation/model_switcher_sheet.dart';
import '../domain/chat_message.dart';
import '../domain/chat_studio_models.dart';
import 'chat_controller.dart';
import 'chat_scroll_anchor.dart';
import 'desktop_chat_stage.dart';
import 'widgets/card_status_hud_sheet.dart';
import 'widgets/chat_chronicle_and_gifts_sheets.dart';
import 'widgets/chat_delights_sheets.dart';
import 'widgets/chat_input_bar.dart';
import 'widgets/chat_rp_tools_sheets.dart';
import 'widgets/cinematic_reveal_widgets.dart';
import 'widgets/context_compiler_and_state_sheets.dart';
import 'widgets/galgame_theater_stage.dart';
import 'widgets/memory_vault_sheet.dart';
import 'widgets/message_item.dart';
import 'widgets/regex_workshop_sheet.dart';
import 'widgets/right_dock_status_panel.dart';
import 'widgets/session_control_drawer.dart';
import 'widgets/stage_micro_fx.dart';
import 'widgets/tavern_phone_and_impersonate_sheets.dart';
import 'widgets/worldline_and_group_sheets.dart';

/// 核心聊天页面
class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({
    super.key,
    required this.characterId,
    this.autoOpenNewChat = false,
  });

  final String characterId;
  final bool autoOpenNewChat;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TavernLive2dController _live2dController = TavernLive2dController();
  final ScrollController _chatScrollController = ScrollController();
  late final ChatScrollAnchorCoordinator _scrollAnchor =
      ChatScrollAnchorCoordinator(scrollController: _chatScrollController);
  CharacterVoiceController? _voiceCtrl;
  bool _showSearchBar = false;
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  List<String> _searchMatchIds = const <String>[];
  int _activeSearchOrder = 0;
  Set<String> _bookmarkedIds = <String>{};
  final Set<String> _selectedGroupMentionIds = <String>{};
  // 静谧赏画生成态控制：生成期间自动隐去文字欣赏背景立绘，生成完毕后优雅浮现新消息
  bool _peekDuringGeneration = false;
  String? _justRevealedMessageId;
  int _revealNonce = 0;
  final ValueNotifier<String?> _externalInputSeed = ValueNotifier<String?>(null);
  bool _autoNewChatTriggered = false;
  Timer? _crossDeviceSyncTimer;
  CardStatusBundle? _cardStatusBundle;
  String _loadedCardStatusChatId = '';
  bool _cardHudCollapsed = false;

  Future<void> _refreshCardStatus(String? chatId, {bool force = false}) async {
    final cleanId = (chatId ?? '').trim();
    if (cleanId.isEmpty) return;
    if (!force && _loadedCardStatusChatId == cleanId && _cardStatusBundle != null) {
      return;
    }
    _loadedCardStatusChatId = cleanId;
    final fetched = await fetchChatCardStatus(cleanId);
    if (!mounted || fetched == null) return;
    setState(() => _cardStatusBundle = fetched);
  }

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voiceCtrl = ref.read(characterVoiceProvider.notifier);
    _chatScrollController.addListener(_onChatScroll);
    unawaited(_loadBookmarks());
    Future.microtask(() {
      if (!mounted) return;
      unawaited(
        ref
            .read(chatSessionProvider(widget.characterId).notifier)
            .refreshRemoteSession(silent: true),
      );
      unawaited(
        ref
            .read(imageGenControllerProvider.notifier)
            .refreshConfig(characterId: widget.characterId),
      );
    });
    if (!_isWidgetTest) {
      _crossDeviceSyncTimer = Timer.periodic(
        const Duration(seconds: 15),
        (_) {
          if (!mounted) return;
          unawaited(
            ref
                .read(chatSessionProvider(widget.characterId).notifier)
                .checkForRemoteUpdates(),
          );
        },
      );
    }
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.characterId != widget.characterId) {
      _cardStatusBundle = null;
      _loadedCardStatusChatId = '';
      _cardHudCollapsed = false;
      unawaited(_loadBookmarks());
      Future.microtask(() {
        if (!mounted) return;
        unawaited(
          ref
              .read(chatSessionProvider(widget.characterId).notifier)
              .refreshRemoteSession(silent: true, bypassThrottle: true),
        );
        unawaited(
          ref
              .read(imageGenControllerProvider.notifier)
              .refreshConfig(characterId: widget.characterId),
        );
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    ref
        .read(chatSessionProvider(widget.characterId).notifier)
        .onAppLifecycleChanged(state);
  }

  Future<void> _loadBookmarks() async {
    final ids = await ChatBookmarkStore.load(widget.characterId);
    if (mounted) setState(() => _bookmarkedIds = ids);
  }

  void _toggleBookmark(String messageId) {
    final next = Set<String>.from(_bookmarkedIds);
    final added = next.add(messageId);
    if (!added) next.remove(messageId);
    setState(() => _bookmarkedIds = next);
    unawaited(ChatBookmarkStore.save(widget.characterId, next));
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
    final hits = messages
        .where((m) => m.content.toLowerCase().contains(q))
        .map((m) => m.id)
        .toList();
    setState(() {
      _searchMatchIds = hits;
      _activeSearchOrder = hits.isEmpty ? 0 : hits.length - 1;
    });
    if (hits.isNotEmpty) _jumpToMessageId(hits.last, messages);
  }

  void _jumpToMessageId(String messageId, List<ChatMessage> messages) {
    unawaited(_scrollAnchor.jumpToMessage(messageId, messages));
  }

  void _onChatScroll() {
    if (_scrollAnchor.handleScrollUpdate() && mounted) {
      setState(() {});
    }
  }

  void _scrollToBottom() {
    _scrollAnchor.scrollToBottom();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _crossDeviceSyncTimer?.cancel();
    _chatScrollController.removeListener(_onChatScroll);
    _chatScrollController.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _externalInputSeed.dispose();
    _voiceCtrl?.stopOnLeaveRoom();
    _live2dController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final characterId = widget.characterId;
    final allCharacters = ref.watch(characterListProvider);
    CharacterCardModel? character;
    for (final c in allCharacters) {
      if (c.id == characterId) {
        character = c;
        break;
      }
    }

    if (character == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('未找到该角色卡'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => context.go('/'),
                child: const Text('返回书架'),
              ),
            ],
          ),
        ),
      );
    }

    final activeChar = character;
    // 电脑桌面端（宽屏 >= 960）自动启用三栏 Galgame 剧场聊天室（左立绘舞台 + 中剧情主幕 + 右常驻控制台）
    // 手机端（含手机打开网页端与 Android App）默认保持原生 App 移动端全屏沉浸聊天布局
    if (isDesktopTavernLayout(context)) {
      return DesktopChatStage(
        character: activeChar,
        live2dController: _live2dController,
        autoOpenNewChat: widget.autoOpenNewChat,
      );
    }

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final currentUser = ref.watch(authControllerProvider).user;
    final session = ref.watch(chatSessionProvider(characterId));
    final controller = ref.read(chatSessionProvider(characterId).notifier);
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);

    // 监听新剧情回复完成：若玩家开启「自动朗读」，自动提取台词与情绪深情念出；
    // 同时在用户上翻查阅旧消息期间统计底部新消息数，不强行拉走阅读视口。
    ref.listen<ChatSessionState>(chatSessionProvider(characterId), (prev, next) {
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
    ref.listen<CharacterVoicePlaybackState>(characterVoiceProvider, (prev, next) {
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
    if ((session.remoteChatId ?? '').isNotEmpty &&
        _loadedCardStatusChatId != session.remoteChatId) {
      Future.microtask(() {
        if (mounted) unawaited(_refreshCardStatus(session.remoteChatId));
      });
    }
    final latestAssistantId =
        messages.isNotEmpty && messages.last.role == MessageRole.assistant
            ? messages.last.id
            : null;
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
        currentMessageCount: session.messages.length,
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

    final isTablet = isTabletTavernLayout(context);
    final hideDialogueForPortrait = prefs.cinematicRevealGeneration &&
        session.isGenerating &&
        !_peekDuringGeneration;

    CharacterStatusData? latestStatus;
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].statusData != null) {
        latestStatus = messages[i].statusData;
        break;
      }
    }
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
    final clicheHits = ClicheRadarAnalyzer.analyze(messages);
    final clicheWarningCount = clicheHits.where((h) => h.count >= 3).length;

    Future<void> openPolaroidForMessage(ChatMessage msg) async {
      final saved = await showCreatePolaroidSheet(
        context,
        characterId: activeChar.id,
        characterName: msg.speakerName?.trim().isNotEmpty == true
            ? msg.speakerName!
            : activeChar.name,
        accentColor: activeChar.accentColor,
        portraitUrl: activeChar.portraitAssetOrUrl ?? '',
        initialQuote: msg.content,
        source: 'tavern',
      );
      if (saved != null && context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 4),
              persist: false,
              content: const Text('📸 已冲印并收入羁绊拍立得相册！'),
              action: SnackBarAction(
                label: '去看看',
                onPressed: () => context.push('/memories'),
              ),
            ),
          );
      }
    }

    void openQuotePosterForMessage(ChatMessage msg) {
      unawaited(
        showQuotePosterSheet(
          context,
          characterName: msg.speakerName?.trim().isNotEmpty == true
              ? msg.speakerName!
              : activeChar.name,
          characterTitle: activeChar.title,
          quoteText: msg.content,
          accentColor: activeChar.accentColor,
          portraitUrl: activeChar.portraitAssetOrUrl,
          status: msg.statusData ?? latestStatus,
          onAlsoSavePolaroid: () => unawaited(openPolaroidForMessage(msg)),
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

    Future<void> openCardStatusHud({
      int? initialTabIndex,
      String? scriptId,
      String? buttonName,
    }) async {
      CardStatusBundle? bundle = _cardStatusBundle;
      final cid = (session.remoteChatId ?? '').trim();
      if (bundle == null && cid.isNotEmpty) {
        bundle = await fetchChatCardStatus(cid);
        if (mounted && bundle != null) {
          setState(() => _cardStatusBundle = bundle);
        }
      }
      if (!mounted) return;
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
        initialTabIndex: initialTabIndex,
        initialScriptId: scriptId,
        initialButtonName: buttonName,
        onBundleUpdated: (updated) {
          if (mounted) setState(() => _cardStatusBundle = updated);
        },
        onSlashCommand: (cmd) => dispatchPluginSandboxSlashCommand(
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
        ),
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      resizeToAvoidBottomInset: true,
      backgroundColor: tokens.scaffoldBg,
      endDrawer: SessionControlDrawer(
        character: activeChar,
        live2dController: _live2dController,
        onStartNewChat: () => unawaited(openStartNewChatDialog()),
        onOpenWorldlines: () => openWorldlineTree(),
        cardStatusBundle: _cardStatusBundle,
        onSlashCommand: (cmd) => dispatchPluginSandboxSlashCommand(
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
        ),
        onRefreshCardStatus: () => unawaited(
          _refreshCardStatus(session.remoteChatId, force: true),
        ),
        onOpenFullCardStatus: () => unawaited(openCardStatusHud()),
      ),
      body: ValueListenableBuilder<AmbientSoundState>(
        valueListenable: AmbientSoundController.instance,
        builder: (context, ambientState, _) {
          final effectiveAmbientEffect =
              (ambientState.autoSceneWeather && detectedScene != null)
                  ? detectedScene.effectType
                  : prefs.preset.ambientEffect;
          final ambientBadgeText = ambientState.isPlaying
              ? '${ambientState.track.emoji} ${ambientState.track.label}'
              : (ambientState.autoSceneWeather && detectedScene != null
                  ? '${detectedScene.emoji} ${detectedScene.label}'
                  : null);
          return Stack(
            fit: StackFit.expand,
            children: [
              PortraitBackdrop(
        character: activeChar,
        dimOpacity: hideDialogueForPortrait ? 0.0 : prefs.backdropDim,
        customBackgroundUrl: prefs.resolveChatBackground(activeChar.id),
        customBackgroundMeta: prefs.resolveChatBackgroundMeta(activeChar.id),
        ambientEffect: effectiveAmbientEffect,
        effectLevel: prefs.effectLevel,
        enableBreathing: prefs.portraitBreathing,
        live2dController: _live2dController,
        child: Center(
          child: ConstrainedBox(
            key: isTablet ? const Key('tablet_chat_center_column') : null,
            constraints: BoxConstraints(
              maxWidth: isTablet ? 740 : double.infinity,
            ),
            child: Column(
              children: [
                // 顶部极简毛玻璃导航栏（窄屏下收紧按钮宽度，优先保障角色名与头衔完整可读）
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      isTablet ? 20 : 12,
                      isTablet ? 10 : 8,
                      isTablet ? 20 : 12,
                      6,
                    ),
                    child: GlassSurface(
                      blur: prefs.glassBlur,
                      borderRadius: BorderRadius.circular(20),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 5,
                      ),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final headerBtnW = isTablet ? 40.0 : 34.0;
                          final headerBtnH = isTablet ? 40.0 : 36.0;
                          final modelPillMaxW = (constraints.maxWidth * 0.28)
                              .clamp(68.0, isTablet ? 168.0 : 118.0);
                          return Row(
                        children: [
                          IconButton(
                            tooltip: '返回酒馆大厅',
                            visualDensity: VisualDensity.compact,
                            constraints: BoxConstraints.tightFor(
                              width: headerBtnW,
                              height: headerBtnH,
                            ),
                            padding: EdgeInsets.zero,
                            icon: Icon(
                              Icons.arrow_back_ios_new_rounded,
                              size: 17,
                              color: tokens.primaryText,
                            ),
                            onPressed: () {
                              if (context.canPop()) {
                                context.pop();
                              } else {
                                context.go('/');
                              }
                            },
                          ),
                          const SizedBox(width: 2),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  activeChar.name,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                Text(
                                  session.isGenerating
                                      ? '正在回应你的话语…'
                                      : activeChar.title,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.2,
                                    color: session.isGenerating
                                        ? activeChar.accentColor
                                        : tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => showModelSwitcherSheet(
                              context,
                              ref,
                              characterId: activeChar.id,
                              currentModel: session.activeModelName,
                              saveImmediately: true,
                            ),
                            child: Container(
                              constraints:
                                  BoxConstraints(maxWidth: modelPillMaxW),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: activeChar.accentColor
                                    .withOpacityCompat(0.14),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: activeChar.accentColor
                                      .withOpacityCompat(0.32),
                                ),
                              ),
                              child: ValueListenableBuilder<
                                  LocalSubscriptionState>(
                                valueListenable:
                                    localSubscriptionManager.stateNotifier,
                                builder: (context, subState, _) {
                                  final label = subState.isActive
                                      ? subState.activeModelId
                                      : (session.lastBilling.isEmpty
                                          ? session.activeModelName
                                          : session.lastBilling
                                              .split('\n')
                                              .first);
                                  final leadIcon = subState.isGemini
                                      ? Icons.auto_awesome_rounded
                                      : (subState.isChatGpt
                                          ? Icons.computer_rounded
                                          : Icons.bolt_rounded);
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        leadIcon,
                                        size: 12.5,
                                        color: activeChar.accentColor,
                                      ),
                                      const SizedBox(width: 3),
                                      Flexible(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          softWrap: false,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.6,
                                            height: 1.22,
                                            fontWeight: FontWeight.w600,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        Icons.arrow_drop_down_rounded,
                                        size: 14,
                                        color: tokens.secondaryText,
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          IconButton(
                            tooltip: switch (prefs.readingMode) {
                              ReadingMode.immersive => '当前：沉浸小说（点击切气泡）',
                              ReadingMode.bubble => '当前：现代气泡（点击切 Galgame）',
                              ReadingMode.galgame => '当前：Galgame 剧场（点击切沉浸）',
                            },
                            visualDensity: VisualDensity.compact,
                            constraints: BoxConstraints.tightFor(
                              width: headerBtnW,
                              height: headerBtnH,
                            ),
                            padding: EdgeInsets.zero,
                            icon: Icon(
                              switch (prefs.readingMode) {
                                ReadingMode.immersive => Icons.auto_stories_rounded,
                                ReadingMode.bubble => Icons.chat_bubble_outline_rounded,
                                ReadingMode.galgame => Icons.theater_comedy_rounded,
                              },
                              size: 18,
                              color: prefs.readingMode == ReadingMode.galgame
                                  ? activeChar.accentColor
                                  : tokens.primaryText,
                            ),
                            onPressed: () {
                              final next = switch (prefs.readingMode) {
                                ReadingMode.immersive => ReadingMode.bubble,
                                ReadingMode.bubble => ReadingMode.galgame,
                                ReadingMode.galgame => ReadingMode.immersive,
                              };
                              ref
                                  .read(uiPreferencesProvider.notifier)
                                  .setReadingMode(next);
                            },
                          ),
                          PopupMenuButton<String>(
                            tooltip: '剧情工具箱',
                            padding: EdgeInsets.zero,
                            offset: const Offset(0, 38),
                            color: Color.alphaBlend(
                              activeChar.accentColor.withOpacityCompat(
                                tokens.isDark ? 0.12 : 0.05,
                              ),
                              tokens.surfaceElevated,
                            ).withOpacityCompat(tokens.isDark ? 0.94 : 0.97),
                            surfaceTintColor: Colors.transparent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: activeChar.accentColor.withOpacityCompat(
                                  tokens.isDark ? 0.40 : 0.28,
                                ),
                              ),
                            ),
                            icon: Icon(
                              Icons.auto_awesome_mosaic_rounded,
                              size: 18,
                              color: tokens.primaryText,
                            ),
                            onSelected: (v) async {
                              if (v == 'new_chat') {
                                unawaited(openStartNewChatDialog());
                              } else if (v == 'companion_chat') {
                                await ref
                                    .read(companionDirectoryProvider.notifier)
                                    .addFriend(activeChar);
                                if (!context.mounted) return;
                                context.push('/companion/${activeChar.id}');
                              } else if (v == 'group_theater') {
                                openGroupTheater();
                              } else if (v == 'worldline_tree') {
                                openWorldlineTree();
                              } else if (v == 'context_compiler') {
                                openContextCompiler();
                              } else if (v == 'story_state') {
                                openStoryStateStudio();
                              } else if (v == 'search') {
                                setState(() => _showSearchBar = true);
                                WidgetsBinding.instance
                                    .addPostFrameCallback((_) {
                                  if (mounted) _searchFocus.requestFocus();
                                });
                              } else if (v == 'bookmarks') {
                                showChatBookmarksDialog(
                                  context: context,
                                  characterId: activeChar.id,
                                  characterName: activeChar.name,
                                  userName: currentUser?.nickname ?? '旅人',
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
                                  onOpenQuotePoster: openQuotePosterForMessage,
                                );
                              } else if (v == 'checkpoints') {
                                showChatCheckpointsDialog(
                                  context: context,
                                  characterName: activeChar.name,
                                  controller: controller,
                                );
                              } else if (v == 'phone_peek') {
                                openPhonePeek();
                              } else if (v == 'impersonate') {
                                openImpersonateSheet();
                              } else if (v == 'chronicle') {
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
                                                  MessageRole.assistant &&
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
                                );
                              } else if (v == 'gift_drawer') {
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
                                        controller.sendUserMessage(snippet),
                                      );
                                    }
                                  },
                                );
                              } else if (v == 'card_status_hud') {
                                unawaited(openCardStatusHud());
                              } else if (v == 'memory_vault' &&
                                  session.remoteChatId != null) {
                                final changed = await showMemoryVaultSheet(
                                  context,
                                  chatId: session.remoteChatId!,
                                  characterName: activeChar.name,
                                  accentColor: activeChar.accentColor,
                                );
                                if (changed && context.mounted) {
                                  await controller.refreshRemoteSession();
                                }
                              } else if (v == 'regex_workshop') {
                                showRegexWorkshopDialog(
                                  context: context,
                                  characterId: activeChar.id,
                                  characterName: activeChar.name,
                                  userName: currentUser?.nickname ?? '旅人',
                                  accentColor: activeChar.accentColor,
                                );
                              } else if (v == 'import_jsonl') {
                                unawaited(openImportJsonlDialog());
                              } else if (v == 'export_novel') {
                                showChatNovelExportDialog(
                                  context: context,
                                  characterName: activeChar.name,
                                  userName: currentUser?.nickname ?? '旅人',
                                  messages: messages,
                                  totalMessages: session.totalMessages,
                                  onLoadFullExport: ({String? worldlineId}) =>
                                      controller.fetchAllMessagesForExport(
                                    worldlineId: worldlineId,
                                  ),
                                );
                              }
                            },
                            itemBuilder: (_) {
                              PopupMenuItem<String> buildToolItem({
                                required String value,
                                required IconData icon,
                                required String label,
                                Color? tint,
                              }) {
                                final tone = tint ?? activeChar.accentColor;
                                return PopupMenuItem<String>(
                                  value: value,
                                  height: 42,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 26,
                                        height: 26,
                                        decoration: BoxDecoration(
                                          color: tone.withOpacityCompat(
                                            tokens.isDark ? 0.18 : 0.12,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        alignment: Alignment.center,
                                        child: Icon(
                                          icon,
                                          size: 15,
                                          color: tone,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Flexible(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.4,
                                            fontWeight: FontWeight.w500,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }

                              return [
                                buildToolItem(
                                  value: 'new_chat',
                                  icon: Icons.add_comment_outlined,
                                  label: '开启新聊天（归档当前对话重开）',
                                  tint: const Color(0xFF10B981),
                                ),
                                buildToolItem(
                                  value: 'companion_chat',
                                  icon: Icons.favorite_rounded,
                                  label: '切到日常好友私聊（共享记忆）',
                                  tint: const Color(0xFFFB7299),
                                ),
                                buildToolItem(
                                  value: 'group_theater',
                                  icon: Icons.groups_rounded,
                                  label: session.groupConfig.isGroupActive
                                      ? '多角色群聊 (${session.groupConfig.members.length}人)'
                                      : '多角色群聊剧场',
                                  tint: const Color(0xFFA855F7),
                                ),
                                buildToolItem(
                                  value: 'worldline_tree',
                                  icon: Icons.account_tree_rounded,
                                  label: '世界线分支树与对比',
                                  tint: const Color(0xFF10B981),
                                ),
                                buildToolItem(
                                  value: 'context_compiler',
                                  icon: Icons.memory_rounded,
                                  label: '上下文编译器与预算',
                                  tint: const Color(0xFF38BDF8),
                                ),
                                buildToolItem(
                                  value: 'story_state',
                                  icon: Icons.analytics_outlined,
                                  label: '剧情状态与关系变量',
                                  tint: const Color(0xFFF59E0B),
                                ),
                                const PopupMenuDivider(height: 8),
                                buildToolItem(
                                  value: 'search',
                                  icon: Icons.search_rounded,
                                  label: '搜剧情关键词',
                                ),
                                buildToolItem(
                                  value: 'bookmarks',
                                  icon: Icons.bookmark_outline_rounded,
                                  label: '金句书签 (${_bookmarkedIds.length})',
                                  tint: const Color(0xFFF59E0B),
                                ),
                                buildToolItem(
                                  value: 'checkpoints',
                                  icon: Icons.flag_outlined,
                                  label: '剧情存档 / 多世界线',
                                  tint: const Color(0xFF10B981),
                                ),
                                buildToolItem(
                                  value: 'phone_peek',
                                  icon: Icons.smartphone_rounded,
                                  label: '偷看 TA 的手机（私信/搜索/备忘录）',
                                  tint: const Color(0xFF0EA5E9),
                                ),
                                buildToolItem(
                                  value: 'impersonate',
                                  icon: Icons.theater_comedy_outlined,
                                  label: 'AI 替身代写（玩家视角接戏）',
                                  tint: const Color(0xFF8B5CF6),
                                ),
                                buildToolItem(
                                  value: 'chronicle',
                                  icon: Icons.auto_stories_rounded,
                                  label: '本场剧目场记本与好感曲线',
                                  tint: const Color(0xFFEC4899),
                                ),
                                buildToolItem(
                                  value: 'gift_drawer',
                                  icon: Icons.card_giftcard_rounded,
                                  label: '随身行囊 · 角色赠礼互动',
                                  tint: const Color(0xFFF59E0B),
                                ),
                                buildToolItem(
                                  value: 'card_status_hud',
                                  icon: Icons.dashboard_customize_rounded,
                                  label: '角色状态栏与卡内扩展',
                                  tint: const Color(0xFFFB7299),
                                ),
                                if (session.remoteChatId != null)
                                  buildToolItem(
                                    value: 'memory_vault',
                                    icon: Icons.auto_awesome_motion_rounded,
                                    label: '记忆工坊 · 压缩上下文（导演适配）',
                                    tint: const Color(0xFF8B5CF6),
                                  ),
                                buildToolItem(
                                  value: 'regex_workshop',
                                  icon: Icons.find_replace_rounded,
                                  label: '正则工坊（展示 / 提示词分离）',
                                  tint: const Color(0xFF06B6D4),
                                ),
                                buildToolItem(
                                  value: 'import_jsonl',
                                  icon: Icons.file_upload_outlined,
                                  label: '导入 SillyTavern 聊天记录 (.jsonl)',
                                  tint: const Color(0xFF38BDF8),
                                ),
                                buildToolItem(
                                  value: 'export_novel',
                                  icon: Icons.menu_book_rounded,
                                  label: '导出轻小说 / .jsonl 存档',
                                ),
                              ];
                            },
                          ),
                          Builder(
                            builder: (scaffoldCtx) => IconButton(
                              tooltip: '会话与外观控制',
                              visualDensity: VisualDensity.compact,
                              constraints: BoxConstraints.tightFor(
                                width: headerBtnW,
                                height: headerBtnH,
                              ),
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                Icons.tune_rounded,
                                size: 19,
                                color: tokens.primaryText,
                              ),
                              onPressed: () =>
                                  Scaffold.of(scaffoldCtx).openEndDrawer(),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),

            if (session.groupConfig.isGroupActive)
              GroupTheaterSeatStrip(
                config: session.groupConfig,
                selectedMentionIds: _selectedGroupMentionIds,
                accentColor: activeChar.accentColor,
                isGenerating: session.isGenerating,
                compact: TavernAdaptiveMetrics.of(context)
                    .shouldCollapseSecondaryChrome,
                onToggleMention: (charId) {
                  setState(() {
                    if (!_selectedGroupMentionIds.remove(charId)) {
                      _selectedGroupMentionIds.add(charId);
                    }
                  });
                },
                onOpenGroupSettings: openGroupTheater,
                onTriggerDirectorTurn: () {
                  final mentions = _selectedGroupMentionIds.toList();
                  setState(_selectedGroupMentionIds.clear);
                  unawaited(
                    controller.sendGroupTurn(
                      mentionedCharacterIds: mentions,
                    ),
                  );
                },
              ),

            if (_showSearchBar)
              ChatInlineSearchBar(
                controller: _searchCtrl,
                focusNode: _searchFocus,
                matchCount: _searchMatchIds.length,
                activeMatchOrder: _activeSearchOrder,
                accentColor: activeChar.accentColor,
                onChanged: (q) => _updateSearchMatches(q, messages),
                onPrev: () {
                  if (_searchMatchIds.isEmpty) return;
                  final next = (_activeSearchOrder - 1 + _searchMatchIds.length) %
                      _searchMatchIds.length;
                  setState(() => _activeSearchOrder = next);
                  _jumpToMessageId(_searchMatchIds[next], messages);
                },
                onNext: () {
                  if (_searchMatchIds.isEmpty) return;
                  final next = (_activeSearchOrder + 1) % _searchMatchIds.length;
                  setState(() => _activeSearchOrder = next);
                  _jumpToMessageId(_searchMatchIds[next], messages);
                },
                onClose: () => setState(() {
                  _showSearchBar = false;
                  _searchCtrl.clear();
                  _searchMatchIds = const <String>[];
                  _activeSearchOrder = 0;
                }),
              ),

            // 聊天内容区（静谧赏画模式下生成期间优雅隐去文字清晰展示背景立绘，生成完毕整段浮现）
            Expanded(
              child: Stack(
                children: [
                  AnimatedOpacity(
                    key: const Key('chat_messages_visibility_layer'),
                    opacity: hideDialogueForPortrait ? 0.0 : 1.0,
                    duration: const Duration(milliseconds: 360),
                    curve: Curves.easeInOutCubic,
                    child: IgnorePointer(
                      ignoring: hideDialogueForPortrait,
                      child: GestureDetector(
                        onTap: () => FocusScope.of(context).unfocus(),
                        child: prefs.readingMode == ReadingMode.galgame
                            ? Consumer(
                                builder: (context, imgRef, _) {
                                  final imgGenState =
                                      imgRef.watch(imageGenControllerProvider);
                                  final galLatestId = latestAssistantId ?? '';
                                  return GalgameTheaterStage(
                                    character: activeChar,
                                    messages: messages,
                                    isGenerating: session.isGenerating,
                                    streamingPatchListenable:
                                        controller.streamingPatchNotifier,
                                    onSelectChoice: (choiceText) {
                                      unawaited(
                                        controller.sendUserMessage(choiceText),
                                      );
                                    },
                                    onSpeakLatest: (latestMsg) {
                                      voiceCtrl.toggleSpeakMessage(
                                        messageId: latestMsg.id,
                                        rawText: latestMsg.content,
                                        character:
                                            resolveVoiceCharacterFor(latestMsg),
                                      );
                                    },
                                    onSwitchBranch: (latestMsg, delta) =>
                                        controller.swipeBranch(
                                      latestMsg.id,
                                      delta,
                                    ),
                                    onRegenerate: controller
                                        .regenerateLastAssistantMessage,
                                    onCreatePolaroid: (latestMsg) => unawaited(
                                      openPolaroidForMessage(latestMsg),
                                    ),
                                    onCreateQuotePoster:
                                        openQuotePosterForMessage,
                                    onGenerateIllustration: (latestMsg) =>
                                        unawaited(
                                      triggerIllustrationForMessage(latestMsg),
                                    ),
                                    isGeneratingIllustration:
                                        galLatestId.isNotEmpty &&
                                            imgGenState.isGeneratingForMessage(
                                              galLatestId,
                                            ),
                                    illustrationStageText: galLatestId.isNotEmpty
                                        ? imgGenState.stageTextForMessage(
                                            galLatestId,
                                          )
                                        : '',
                                    illustrationError: galLatestId.isNotEmpty
                                        ? imgGenState.errorForMessage(
                                            galLatestId,
                                          )
                                        : null,
                                    onRetryIllustrationDirect: (latestMsg) =>
                                        unawaited(
                                      triggerIllustrationForMessage(
                                        latestMsg,
                                        forceDirect: true,
                                      ),
                                    ),
                                    onEditPromptRetryIllustration:
                                        (latestMsg) => unawaited(
                                      triggerIllustrationForMessage(
                                        latestMsg,
                                        forceOpenComposer: true,
                                      ),
                                    ),
                                    onDismissIllustrationError: (latestMsg) =>
                                        ref
                                            .read(
                                              imageGenControllerProvider
                                                  .notifier,
                                            )
                                            .clearFailureForMessage(
                                              latestMsg.id,
                                            ),
                                    onContinueLatest: (latestMsg) => unawaited(
                                      continueMessageWithUndo(latestMsg),
                                    ),
                                  );
                                },
                              )
                            : ListView.builder(
                      controller: _chatScrollController,
                      reverse: true,
                      addAutomaticKeepAlives: false,
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.only(top: 10, bottom: 14),
                      itemCount:
                          messages.length + (session.hasMoreHistory ? 1 : 0),
                      itemBuilder: (context, reversedIndex) {
                    if (session.hasMoreHistory &&
                        reversedIndex == messages.length) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                        child: Center(
                          child: Material(
                            color: tokens.surfaceElevated.withOpacityCompat(0.88),
                            shape: StadiumBorder(
                              side: BorderSide(
                                color: tokens.glassBorder,
                                width: 0.9,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: session.isLoadingMore
                                  ? null
                                  : () => _scrollAnchor
                                      .preserveOffsetWhileLoadingOlder(
                                        controller.loadOlderMessages,
                                      ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 7,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (session.isLoadingMore) ...[
                                      SizedBox(
                                        width: 12,
                                        height: 12,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: activeChar.accentColor,
                                        ),
                                      ),
                                      const SizedBox(width: 7),
                                      Text(
                                        '正在加载更早记录…',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ] else ...[
                                      Icon(
                                        Icons.history_rounded,
                                        size: 14,
                                        color: activeChar.accentColor,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        '加载更早的对话记录',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.primaryText,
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
                    final msgIndex = messages.length - 1 - reversedIndex;
                    final msg = messages[msgIndex];
                    final activePortraitType = activeChar.effectivePortraitType;
                    // 动图（WebP/GIF）全消息自动循环；循环视频在 Web 端全可视消息可动，
                    // Android 端限制最新 3 条 AI 消息开视频解码，防止硬件解码器超限黑屏；Live2D 限制最新 1 条。
                    var allowDynamicAvatar = true;
                    if (msg.role == MessageRole.assistant) {
                      if (activePortraitType == PortraitMediaType.video &&
                          !kIsWeb) {
                        var newerAiCount = 0;
                        for (var k = messages.length - 1; k > msgIndex; k--) {
                          if (messages[k].role == MessageRole.assistant) {
                            newerAiCount++;
                          }
                        }
                        allowDynamicAvatar = newerAiCount < 3;
                      } else if (activePortraitType ==
                          PortraitMediaType.live2d) {
                        allowDynamicAvatar = msg.id == latestAssistantId;
                      }
                    }
                    return KeyedSubtree(
                      key: _scrollAnchor.keyForMessage(msg.id),
                      child: CinematicMessageReveal(
                        key: ValueKey(
                          'reveal_${msg.id}_${msg.id == _justRevealedMessageId ? _revealNonce : 0}',
                        ),
                        animate: prefs.cinematicRevealGeneration &&
                            msg.id == _justRevealedMessageId &&
                            !msg.isStreaming,
                        child: Consumer(
                          builder: (context, voiceRef, _) {
                            final voiceState = voiceRef.watch(characterVoiceProvider);
                            final imgGenState = voiceRef.watch(imageGenControllerProvider);
                            return ChatMessageItem(
                        key: ValueKey(msg.id),
                        message: msg,
                      isGenerating: session.isGenerating,
                      characterName: activeChar.name,
                      characterPortrait: activeChar.avatarMediaSource,
                      characterPortraitType: activePortraitType,
                      characterPortraitMeta: activeChar.portraitMeta,
                      enableDynamicCharacterAvatar: allowDynamicAvatar,
                      userName: currentUser?.nickname,
                      userAvatar: currentUser?.avatarUrl,
                      accentColor: activeChar.accentColor,
                      isLatestAssistant: msg.id == latestAssistantId,
                      showAffinity: session.enableAffinity,
                      prefs: prefs,
                      onSwipeBranch: (delta) =>
                          controller.swipeBranch(msg.id, delta),
                      onRegenerate: controller.regenerateLastAssistantMessage,
                      onEdit: (newText) =>
                          controller.editMessage(msg.id, newText),
                      onDelete: () => controller.deleteMessage(msg.id),
                      onPlayVoice: msg.role == MessageRole.assistant &&
                              !msg.isErrorPlaceholder
                          ? () => voiceCtrl.toggleSpeakMessage(
                                messageId: msg.id,
                                rawText: msg.content,
                                character: resolveVoiceCharacterFor(msg),
                              )
                          : null,
                      onPeekInnerThought: msg.role == MessageRole.assistant &&
                              !msg.isErrorPlaceholder
                          ? () => showInnerThoughtSheet(
                                context,
                                characterId: activeChar.id,
                                characterName:
                                    msg.speakerName?.trim().isNotEmpty == true
                                        ? msg.speakerName!
                                        : activeChar.name,
                                accentColor: activeChar.accentColor,
                                portraitUrl: activeChar.portraitAssetOrUrl,
                                messageContent: msg.content,
                                source: 'tavern',
                              )
                          : null,
                      onCreatePolaroid: msg.content.trim().isNotEmpty &&
                              !msg.isErrorPlaceholder
                          ? () => unawaited(openPolaroidForMessage(msg))
                          : null,
                      onCreateQuotePoster: msg.content.trim().isNotEmpty &&
                              !msg.isErrorPlaceholder
                          ? () => openQuotePosterForMessage(msg)
                          : null,
                      onGenerateIllustration:
                          msg.role == MessageRole.assistant &&
                                  !msg.isErrorPlaceholder &&
                                  msg.content.trim().isNotEmpty
                              ? () => unawaited(
                                    triggerIllustrationForMessage(msg),
                                  )
                              : null,
                      onContinueMessage: msg.role == MessageRole.assistant &&
                              !msg.isErrorPlaceholder &&
                              !msg.isStreaming &&
                              !msg.isVoice &&
                              msg.content.trim().isNotEmpty
                          ? () => unawaited(continueMessageWithUndo(msg))
                          : null,
                      onSelectPresetChoice: msg.role == MessageRole.assistant &&
                              !msg.isErrorPlaceholder
                          ? (choiceText) {
                              if (!session.isGenerating) {
                                unawaited(
                                  controller
                                      .sendUserMessage(choiceText)
                                      .then((ok) {
                                    if (ok) {
                                      _scrollAnchor.scrollOnSendIfFollowing();
                                    }
                                  }),
                                );
                              }
                            }
                          : null,
                      onFillPresetChoice: msg.role == MessageRole.assistant &&
                              !msg.isErrorPlaceholder
                          ? (choiceText) {
                              _externalInputSeed.value = null;
                              _externalInputSeed.value = choiceText;
                            }
                          : null,
                      isGeneratingIllustration:
                          imgGenState.isGeneratingForMessage(msg.id),
                      illustrationStageText:
                          imgGenState.stageTextForMessage(msg.id),
                      illustrationError: imgGenState.errorForMessage(msg.id),
                      onRetryIllustrationDirect:
                          msg.role == MessageRole.assistant &&
                                  !msg.isErrorPlaceholder &&
                                  msg.content.trim().isNotEmpty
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
                                  msg.content.trim().isNotEmpty
                              ? () => unawaited(
                                    triggerIllustrationForMessage(
                                      msg,
                                      forceOpenComposer: true,
                                    ),
                                  )
                              : null,
                      onDismissIllustrationError: () => ref
                          .read(imageGenControllerProvider.notifier)
                          .clearFailureForMessage(msg.id),
                      onRegenerateIllustration: (item) => unawaited(
                        triggerIllustrationForMessage(
                          msg,
                          forceOpenComposer: true,
                          initialPrompt: item.prompt,
                          initialNegative: item.negativePrompt,
                        ),
                      ),
                      onUseIllustrationAsBackground:
                          handleUseIllustrationAsBackground,
                      onDeleteIllustration: (item) => unawaited(
                        handleDeleteIllustration(msg, item),
                      ),
                      isVoiceLoading: voiceState.isSynthesizingMessage(msg.id),
                      isVoicePlaying: voiceState.isPlayingMessage(msg.id),
                      voiceEmotionLabel: voiceState.isPlayingMessage(msg.id)
                          ? voiceState.emotionLabel
                          : '',
                      streamingPatchListenable:
                          (msg.isStreaming && !hideDialogueForPortrait)
                              ? controller.streamingPatchNotifier
                              : null,
                      isBookmarked: _bookmarkedIds.contains(msg.id),
                      onToggleBookmark: () => _toggleBookmark(msg.id),
                      onCreateCheckpoint: () => showChatCheckpointsDialog(
                        context: context,
                        characterName: activeChar.name,
                        controller: controller,
                        prefillUpToMessageId: msg.id,
                        prefillFloor: msgIndex + 1,
                      ),
                      onForkWorldline: () => openWorldlineTree(
                        forkMessageId: msg.id,
                        forkFloor: msgIndex + 1,
                      ),
                      onOpenStoryState: openStoryStateStudio,
                      onToggleCleanDraft: (restore) =>
                          controller.toggleMessageCleanDraft(
                        msg.id,
                        restore: restore,
                      ),
                      isSearchHighlighted: _searchMatchIds.isNotEmpty &&
                          _activeSearchOrder < _searchMatchIds.length &&
                          _searchMatchIds[_activeSearchOrder] == msg.id,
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
                      onPeekMessages: () =>
                          setState(() => _peekDuringGeneration = true),
                      onStop: controller.stopGeneration,
                    ),
                  if (!hideDialogueForPortrait &&
                      prefs.readingMode != ReadingMode.galgame &&
                      _scrollAnchor.showScrollToBottom)
                    Positioned(
                      right: 16,
                      bottom: 14,
                      child: Material(
                        color: tokens.surfaceElevated.withOpacityCompat(0.94),
                        elevation: 4,
                        shadowColor: Colors.black.withOpacityCompat(0.24),
                        shape: StadiumBorder(
                          side: BorderSide(
                            color: activeChar.accentColor
                                .withOpacityCompat(0.45),
                          ),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: _scrollToBottom,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 8,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  session.isGenerating
                                      ? Icons.auto_awesome_rounded
                                      : Icons.south_rounded,
                                  size: 15,
                                  color: activeChar.accentColor,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  session.isGenerating
                                      ? '正在生成，回到底部'
                                      : _scrollAnchor.unreadWhileAway > 0
                                          ? '新消息 ${_scrollAnchor.unreadWhileAway} 条 · 回到底部'
                                          : '回到底部',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  // 好感跳动 +♥ 飘字与羁绊里程碑解锁浮层（悬浮在舞台顶部，零布局跳动、不阻塞下方点击；关闭好感度系统时隐藏）
                  if (!hideDialogueForPortrait && session.enableAffinity)
                    Positioned(
                      top: 8,
                      left: 12,
                      right: 12,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: AffectionDeltaOverlay(
                          characterId: activeChar.id,
                          characterName: activeChar.name,
                          affinity: latestStatus?.affinity,
                          accentColor: activeChar.accentColor,
                          onSnapMilestonePolaroid: messages.isNotEmpty
                              ? () => unawaited(
                                    openPolaroidForMessage(messages.last),
                                  )
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            if (session.streamError != null &&
                session.streamError!.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.surfaceElevated.withOpacityCompat(0.94),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: activeChar.accentColor.withOpacityCompat(0.45),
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
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: session.isGenerating
                            ? null
                            : (session.retry?.run ??
                                controller.regenerateLastAssistantMessage),
                        child: Text(session.retry?.label ?? '重新生成'),
                      ),
                      IconButton(
                        tooltip: '关闭提示',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 30,
                          height: 30,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: controller.clearStreamError,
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

            // 角色卡自带状态栏 / MVU / 脚本快捷胶囊条（仅自带扩展或状态栏的角色卡出现，可一键收起）
            if (_cardStatusBundle != null && _cardStatusBundle!.hasCardHud)
              CardStatusQuickBar(
                bundle: _cardStatusBundle!,
                accentColor: activeChar.accentColor,
                collapsed: _cardHudCollapsed,
                onToggleCollapsed: () =>
                    setState(() => _cardHudCollapsed = !_cardHudCollapsed),
                onOpenStatusPanel: () => unawaited(openCardStatusHud()),
                onOpenScriptButton: (btn) => unawaited(
                  openCardStatusHud(
                    initialTabIndex: 1,
                    scriptId: btn.scriptId,
                    buttonName: btn.name,
                  ),
                ),
              ),

            // 底部悬浮输入栏（支持会话级草稿持久化、发送失败防丢稿与文字/语音双模发送）
            ChatInputBar(
              draftKey:
                  '${currentUser?.id ?? 'guest'}::${activeChar.id}${session.remoteChatId != null ? '::${session.remoteChatId}' : ''}',
              characterId: activeChar.id,
              characterName: activeChar.name,
              recentContext: messages.isNotEmpty ? messages.last.content : '',
              onFetchSuggestions: controller.fetchReplySuggestions,
              costEstimateListenable: controller.costEstimateNotifier,
              onDraftChanged: controller.scheduleCostEstimate,
              directorWhisper: session.directorWhisper,
              onDirectorWhisperChanged: controller.setDirectorWhisper,
              bannedPhraseCount: session.bannedPhrases.length,
              clicheWarningCount: clicheWarningCount,
              onOpenClicheRadar: () => showClicheRadarSheet(
                context,
                characterName: activeChar.name,
                accentColor: activeChar.accentColor,
                messages: messages,
                activeBannedPhrases: session.bannedPhrases,
                onUpdateBannedPhrases: controller.setBannedPhrases,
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
                onJumpToMessage: (id) => _jumpToMessageId(id, messages),
                onUseIllustrationAsBackground:
                    handleUseIllustrationAsBackground,
                onGenerateLatestIllustration: () {
                  final latestAssistant =
                      messages.cast<ChatMessage?>().lastWhere(
                    (m) =>
                        m?.role == MessageRole.assistant &&
                        (m?.content.trim().isNotEmpty ?? false),
                    orElse: () => null,
                  );
                  if (latestAssistant != null) {
                    unawaited(triggerIllustrationForMessage(latestAssistant));
                  }
                },
              ),
              onTriggerLatestIllustration: () {
                final latestAssistant = messages.cast<ChatMessage?>().lastWhere(
                  (m) =>
                      m?.role == MessageRole.assistant &&
                      (m?.content.trim().isNotEmpty ?? false),
                  orElse: () => null,
                );
                if (latestAssistant != null) {
                  unawaited(triggerIllustrationForMessage(latestAssistant));
                }
              },
              onOpenPhonePeek: openPhonePeek,
              onOpenImpersonate: openImpersonateSheet,
              onOpenPlugins: () =>
                  context.push('/plugins?characterId=${activeChar.id}'),
              pluginSlashCommands:
                  ref.watch(pluginCenterProvider).slashCommands,
              onContinueLatest: continueLatestAssistant,
              onStartNewChat: () => unawaited(openStartNewChatDialog()),
              externalInputSeed: _externalInputSeed,
              ambientBadgeText: ambientBadgeText,
              isGenerating: session.isGenerating,
              accentColor: activeChar.accentColor,
              blur: prefs.glassBlur,
              onSend: (text) async {
                final mentions = _selectedGroupMentionIds.toList();
                final ok = await controller.sendUserMessage(
                  text,
                  mentionedCharacterIds: mentions,
                );
                if (ok) {
                  if (_selectedGroupMentionIds.isNotEmpty && mounted) {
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
                    if (ok) _scrollAnchor.scrollOnSendIfFollowing();
                  }),
                );
              },
              onStop: controller.stopGeneration,
            ),
          ],
        ),
        ),
        ),
      ),
              FloatingPluginOverlay(
                characterId: activeChar.id,
                chatRevision: session.completedAssistantNonce,
                activePresetId: session.presetId,
                topClearance: 72,
                bottomClearance: 164,
                onSlashCommand: (cmd) => dispatchPluginSandboxSlashCommand(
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
                ),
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
                  _scaffoldKey.currentState?.openEndDrawer();
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
