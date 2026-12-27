import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../chat/presentation/widgets/cinematic_reveal_widgets.dart';
import '../../chat/presentation/widgets/styled_message_bubble.dart';
import '../../fun_modes/presentation/memories_and_achievements_screen.dart';
import '../../play_modes/presentation/inner_thought_and_diary_sheets.dart';
import '../../settings/presentation/widgets/bubble_style_studio_sheet.dart';
import '../domain/companion_models.dart';
import 'companion_controller.dart';
import 'companion_model_tile.dart';
import 'companion_preferences.dart';
import 'widgets/companion_voice_bubble.dart';

/// 角色好友 / 伴侣日常私聊界面（微信风短气泡 + 全屏立绘背景 + 静谧生成赏立绘 + 共享酒馆剧情记忆）
class CompanionChatScreen extends ConsumerStatefulWidget {
  const CompanionChatScreen({
    super.key,
    required this.characterId,
  });

  final String characterId;

  @override
  ConsumerState<CompanionChatScreen> createState() =>
      _CompanionChatScreenState();
}

class _CompanionChatScreenState extends ConsumerState<CompanionChatScreen>
    with WidgetsBindingObserver {
  final TextEditingController _inputCtrl = TextEditingController();
  late final FocusNode _inputFocus = FocusNode(onKeyEvent: _handleKeyEvent);
  final ScrollController _scrollCtrl = ScrollController();
  bool _showPlusTray = false;
  bool _peekDuringGeneration = false;
  CompanionMessageModel? _replyingTo;
  CharacterVoiceController? _voiceCtrl;
  Timer? _syncTimer;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voiceCtrl = ref.read(characterVoiceProvider.notifier);
    Future.microtask(() {
      if (!mounted) return;
      unawaited(
        ref
            .read(companionChatProvider(widget.characterId).notifier)
            .load(silent: true),
      );
    });
    if (!_isWidgetTest) {
      _syncTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        if (!mounted) return;
        unawaited(
          ref
              .read(companionChatProvider(widget.characterId).notifier)
              .load(silent: true),
        );
      });
    }
  }

  @override
  void didUpdateWidget(covariant CompanionChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.characterId != widget.characterId) {
      Future.microtask(() {
        if (!mounted) return;
        unawaited(
          ref
              .read(companionChatProvider(widget.characterId).notifier)
              .load(silent: true),
        );
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(
        ref
            .read(companionChatProvider(widget.characterId).notifier)
            .load(silent: true),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncTimer?.cancel();
    _voiceCtrl?.stopOnLeaveRoom();
    stopCompanionVoicePlayback();
    _inputCtrl.dispose();
    _inputFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;
    final composing = _inputCtrl.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final metrics = TavernAdaptiveMetrics.of(context);
    final shortcut = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (metrics.isTouchPrimary) {
      if (!shortcut) return KeyEventResult.ignored;
    } else if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    _submitText();
    return KeyEventResult.handled;
  }

  Future<void> _submitText([String? overrideText]) async {
    final text = (overrideText ?? _inputCtrl.text).trim();
    if (text.isEmpty) return;
    if (ref.read(companionChatProvider(widget.characterId)).isSending) return;
    if (overrideText == null) _inputCtrl.clear();
    final replyTarget = _replyingTo;
    setState(() {
      _showPlusTray = false;
      _peekDuringGeneration = false;
      _replyingTo = null;
    });
    final payload = <String, dynamic>{
      if (replyTarget != null)
        'replyTo': {
          'id': replyTarget.id,
          'role': replyTarget.role,
          'content': replyTarget.content,
        },
    };
    final ok = await ref
        .read(companionChatProvider(widget.characterId).notifier)
        .sendMessage(msgType: 'text', content: text, payload: payload);
    if (!mounted) return;
    if (ok) {
      _scrollToBottom();
    } else if (overrideText == null && _inputCtrl.text.isEmpty) {
      _inputCtrl.text = text;
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    });
  }

  bool _guardCanSend() {
    final isSending = ref.read(companionChatProvider(widget.characterId)).isSending;
    if (!isSending) return true;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('正在等待 TA 回复，请稍后再发送～'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    return false;
  }

  Future<void> _openMessageActions(
    CompanionMessageModel msg, {
    required bool canRegenerate,
  }) async {
    final tokens = context.tavernTokens;
    final notifier = ref.read(companionChatProvider(widget.characterId).notifier);
    final canContinue = !msg.isUser &&
        msg.msgType == 'text' &&
        msg.content.trim().isNotEmpty;
    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 380,
      builder: (ctx) => Material(
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: tokens.glassBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              0,
              8,
              0,
              MediaQuery.viewPaddingOf(ctx).bottom + 12,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canContinue)
                  ListTile(
                    key: const Key('companion_action_continue'),
                    leading: const Icon(
                      Icons.edit_road_rounded,
                      color: Color(0xFF10B981),
                    ),
                    title: Text(
                      '✍️ 续写这一段（保留原文接续）',
                      style: TextStyle(color: tokens.primaryText),
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      final messenger = ScaffoldMessenger.of(context);
                      messenger
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          const SnackBar(
                            content: Text('✍️ 正在紧贴末尾无缝续写…'),
                            duration: Duration(seconds: 2),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      final res =
                          await notifier.continueAssistantMessage(msg.id);
                      if (!mounted) return;
                      messenger.hideCurrentSnackBar();
                      if (res.ok) {
                        _scrollToBottom();
                        messenger.showSnackBar(
                          const SnackBar(
                            content: Text('✍️ 已无缝续写并拼接至本条消息末尾'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
                  ),
                if (canRegenerate)
                  ListTile(
                    key: const Key('companion_action_rewrite'),
                    leading: Icon(
                      Icons.refresh_rounded,
                      color: tokens.secondaryAccent,
                    ),
                    title: Text(
                      '🔄 重写此条回复（重新生成）',
                      style: TextStyle(color: tokens.primaryText),
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      setState(() => _peekDuringGeneration = false);
                      final ok = await notifier.regenerateLastReply();
                      if (ok && mounted) _scrollToBottom();
                    },
                  ),
                ListTile(
                  leading: Icon(Icons.copy_rounded, color: tokens.primaryText),
                  title: Text('复制消息', style: TextStyle(color: tokens.primaryText)),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: msg.content));
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('已复制到剪贴板'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                ),
              ListTile(
                leading: Icon(Icons.reply_rounded, color: tokens.primaryText),
                title: Text('引用回复', style: TextStyle(color: tokens.primaryText)),
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() => _replyingTo = msg);
                  _inputFocus.requestFocus();
                },
              ),
              if (!msg.isUser &&
                  msg.msgType == 'text' &&
                  msg.content.trim().isNotEmpty)
                ListTile(
                  leading: Icon(Icons.volume_up_rounded, color: tokens.accent),
                  title: Text('🔊 转语音朗读', style: TextStyle(color: tokens.primaryText)),
                  onTap: () {
                    Navigator.pop(ctx);
                    final comp = ref
                        .read(companionChatProvider(widget.characterId))
                        .companion;
                    playCompanionTextAsVoice(
                      context,
                      characterId: widget.characterId,
                      text: msg.content,
                      voiceId: comp?.voiceId ?? '',
                    );
                  },
                ),
              if (!msg.isUser && msg.content.trim().isNotEmpty)
                ListTile(
                  leading: Icon(Icons.psychology_alt_rounded, color: tokens.accent),
                  title: Text('🔮 偷看 TA 此刻心声', style: TextStyle(color: tokens.primaryText)),
                  onTap: () {
                    Navigator.pop(ctx);
                    final comp = ref
                        .read(companionChatProvider(widget.characterId))
                        .companion;
                    showInnerThoughtSheet(
                      context,
                      characterId: widget.characterId,
                      characterName: comp?.displayName ?? 'TA',
                      accentColor: comp?.accentColor ?? tokens.accent,
                      portraitUrl: comp?.portraitUrl,
                      messageContent: msg.content,
                      source: 'companion',
                    );
                  },
                ),
              if (msg.content.trim().isNotEmpty)
                ListTile(
                  leading: Icon(Icons.camera_alt_rounded, color: tokens.accent),
                  title: Text('📸 定格为心动拍立得', style: TextStyle(color: tokens.primaryText)),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final comp = ref
                        .read(companionChatProvider(widget.characterId))
                        .companion;
                    final saved = await showCreatePolaroidSheet(
                      context,
                      characterId: widget.characterId,
                      characterName: comp?.displayName ?? 'TA',
                      accentColor: comp?.accentColor ?? tokens.accent,
                      portraitUrl: comp?.portraitUrl ?? '',
                      initialQuote: msg.content,
                      source: 'companion',
                    );
                    if (saved != null && mounted) {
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
                  },
                ),
              if (msg.content.trim().isNotEmpty)
                ListTile(
                  leading: Icon(Icons.bookmark_add_outlined, color: tokens.accent),
                  title: Text('记住这句', style: TextStyle(color: tokens.primaryText)),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final ok = await notifier.pinMessageToMemory(msg.content);
                    if (mounted && ok) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('已写入伴侣日常记忆'),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    }
                  },
                ),
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
                title: Text('删除消息', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () async {
                  Navigator.pop(ctx);
                  await notifier.deleteMessage(msg.id);
                },
              ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openLocationSheet() async {
    if (!_guardCanSend()) return;
    final tokens = context.tavernTokens;
    const presets = <String>[
      '猫咖角落窗边',
      '深夜大排档',
      '海边落日灯塔',
      '图书馆自习室',
      '电玩城抓娃娃机旁',
      '天台吹晚风',
    ];
    final chosen = await showTavernAdaptiveModal<String>(
      context: context,
      desktopMaxWidth: 440,
      builder: (ctx) => _ScopedTextControllerBuilder(
        builder: (_, placeCtrl) => Container(
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: tokens.glassBorder),
          ),
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('📍', style: TextStyle(fontSize: 20)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '分享位置给 TA',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: placeCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: '输入任意地名（正经打卡或整活地名都行）…',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: (v) {
                  if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
                },
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: presets
                    .map(
                      (p) => ActionChip(
                        label: Text(p),
                        onPressed: () => Navigator.pop(ctx, p),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    final v = placeCtrl.text.trim();
                    if (v.isNotEmpty) Navigator.pop(ctx, v);
                  },
                  child: const Text('发送位置卡片'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    setState(() {
      _showPlusTray = false;
      _peekDuringGeneration = false;
    });
    final ok = await ref
        .read(companionChatProvider(widget.characterId).notifier)
        .sendMessage(
      msgType: 'location',
      content: chosen,
      payload: {'placeName': chosen, 'subtitle': '分享了位置给 TA'},
    );
    if (ok && mounted) _scrollToBottom();
  }

  Future<void> _openStickerSheet() async {
    if (!_guardCanSend()) return;
    final tokens = context.tavernTokens;
    var pickedOnce = false;
    final picked = await showTavernAdaptiveModal<CompanionStickerOption>(
      context: context,
      desktopMaxWidth: 460,
      builder: (ctx) => Material(
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: tokens.glassBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Text('🦊', style: TextStyle(fontSize: 20)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '萌宠表情贴纸',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 290,
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                  ),
                  itemCount: CompanionStickerOption.catalog.length,
                  itemBuilder: (_, idx) {
                    final st = CompanionStickerOption.catalog[idx];
                    return Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: Key('companion_sticker_item_${st.id}'),
                        borderRadius: BorderRadius.circular(18),
                        onTap: () {
                          if (pickedOnce) return;
                          pickedOnce = true;
                          Navigator.pop(ctx, st);
                        },
                        child: Center(
                          child: CompanionStickerArt(
                            stickerId: st.id,
                            size: 74,
                            enableSelfBounce: false,
                          ),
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
    );
    if (picked == null || !mounted) return;
    final replyTarget = _replyingTo;
    setState(() {
      _showPlusTray = false;
      _peekDuringGeneration = false;
      _replyingTo = null;
    });
    final payload = <String, dynamic>{
      'stickerId': picked.id,
      'label': picked.label,
      if (replyTarget != null)
        'replyTo': {
          'id': replyTarget.id,
          'role': replyTarget.role,
          'content': replyTarget.content,
        },
    };
    final ok = await ref
        .read(companionChatProvider(widget.characterId).notifier)
        .sendMessage(
      msgType: 'sticker',
      content: '[${picked.label}]',
      payload: payload,
    );
    if (ok && mounted) _scrollToBottom();
  }

  Future<void> _openGiftSheet() async {
    if (!_guardCanSend()) return;
    final tokens = context.tavernTokens;
    final picked = await showTavernAdaptiveModal<CompanionGiftOption>(
      context: context,
      desktopMaxWidth: 460,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: tokens.glassBorder),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Text('🎁', style: TextStyle(fontSize: 20)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '送 TA 一份小礼物（亲密度 +3）',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(ctx),
                  icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 280,
              child: GridView.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 2.3,
                ),
                itemCount: CompanionGiftOption.catalog.length,
                itemBuilder: (_, idx) {
                  final gift = CompanionGiftOption.catalog[idx];
                  return Material(
                    color: tokens.surfaceGlass.withOpacityCompat(0.8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(color: tokens.glassBorder),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => Navigator.pop(ctx, gift),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            Text(gift.emoji, style: const TextStyle(fontSize: 24)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    gift.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.8,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  Text(
                                    gift.note,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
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
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _showPlusTray = false;
      _peekDuringGeneration = false;
    });
    final ok = await ref
        .read(companionChatProvider(widget.characterId).notifier)
        .sendMessage(
      msgType: 'gift',
      content: picked.name,
      payload: {
        'giftName': picked.name,
        'giftEmoji': picked.emoji,
        'note': picked.note,
      },
    );
    if (ok && mounted) _scrollToBottom();
  }

  Future<void> _openSharedMemorySheet(
    CharacterCardModel activeChar,
    CompanionChatState chatState,
  ) async {
    final tokens = context.tavernTokens;
    final mem = chatState.sharedMemory;
    final st = mem.storyState;

    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 560,
      builder: (ctx) => _ScopedTextControllerBuilder(
        initialText: mem.companionMemoryNote,
        builder: (_, noteCtrl) => Container(
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: tokens.glassBorder),
          ),
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('🏺', style: TextStyle(fontSize: 20)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${activeChar.name} · 跨模式共享记忆罐',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          Text(
                            '酒馆剧情里的记忆自动保留到日常好友聊天，亦可一键同步回酒馆',
                            style: TextStyle(
                              fontSize: 11.8,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: activeChar.accentColor.withOpacityCompat(0.10),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: activeChar.accentColor.withOpacityCompat(0.32),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.auto_stories_rounded,
                            size: 16,
                            color: activeChar.accentColor,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            mem.hasTavernSession
                                ? '已实时继承酒馆剧情记忆'
                                : '尚未在酒馆开启正式剧情',
                            style: TextStyle(
                              fontSize: 13.2,
                              fontWeight: FontWeight.w700,
                              color: activeChar.accentColor,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (st.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '关系档案：好感 ${st['affinity'] ?? 60} · 信任 ${st['trust'] ?? 50}'
                            '${(st['relationshipStage'] ?? '').toString().isNotEmpty ? ' · ${st['relationshipStage']}' : ''}'
                            '${(st['location'] ?? '').toString().isNotEmpty ? ' · 上次地点：${st['location']}' : ''}',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                      if (mem.tavernMemoryNote.isNotEmpty)
                        Text(
                          '长期记忆：${mem.tavernMemoryNote}',
                          style: TextStyle(
                            fontSize: 12.4,
                            height: 1.45,
                            color: tokens.primaryText,
                          ),
                        )
                      else if (mem.recentTavernHighlights.isNotEmpty)
                        Text(
                          '近期剧情：${mem.recentTavernHighlights.last}',
                          style: TextStyle(
                            fontSize: 12.4,
                            height: 1.45,
                            color: tokens.primaryText,
                          ),
                        )
                      else
                        Text(
                          '当你进入酒馆剧情产生互动或记录剧情记忆后，TA 在好友日常私聊中会自动牢记一切约定与事件。',
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.secondaryText,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '日常私聊补充备忘（双方共享）',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: noteCtrl,
                  minLines: 3,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    hintText: '记下你们日常约好的事、TA 的小习惯或昵称暗号…',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final ctrl = ref.read(
                          companionChatProvider(widget.characterId).notifier,
                        );
                        final bool synced;
                        try {
                          await ctrl.saveCompanionMemory(noteCtrl.text);
                          synced = await ctrl.syncMemoryToTavern();
                        } catch (e) {
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('同步失败，$e')),
                            );
                          }
                          return;
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                synced
                                    ? '已将日常记忆同步写入酒馆剧情记忆！'
                                    : '已保存本地日常记忆（登录后可双向同步云端酒馆记忆）',
                              ),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.sync_rounded, size: 16),
                      label: const Text('同步回酒馆剧情'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: activeChar.accentColor,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () async {
                        await ref
                            .read(
                              companionChatProvider(widget.characterId).notifier,
                            )
                            .saveCompanionMemory(noteCtrl.text);
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('日常共享记忆已保存')),
                          );
                        }
                      },
                      child: const Text('保存记忆'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openPhoneSheet(CharacterCardModel activeChar) async {
    final tokens = context.tavernTokens;
    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 440,
      builder: (ctx) => Consumer(
        builder: (_, innerRef, __) {
          final st = innerRef.watch(companionChatProvider(widget.characterId));
          final phone = st.phone;
          return Container(
            decoration: BoxDecoration(
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: activeChar.accentColor.withOpacityCompat(0.38),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('📱', style: TextStyle(fontSize: 20)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${activeChar.name} 的手机',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withOpacityCompat(0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '🔋 ${phone.battery}%',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF10B981),
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _PhoneInfoRow(
                  icon: Icons.schedule_rounded,
                  label: '此刻正在',
                  value: phone.currentActivity,
                  accent: activeChar.accentColor,
                ),
                const SizedBox(height: 8),
                _PhoneInfoRow(
                  icon: Icons.music_note_rounded,
                  label: '正在循环',
                  value: phone.listeningSong,
                  accent: activeChar.accentColor,
                ),
                const SizedBox(height: 12),
                Text(
                  '便签备忘录',
                  style: TextStyle(
                    fontSize: 12.8,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 6),
                for (final note in phone.memoNotes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '• ',
                          style: TextStyle(
                            color: activeChar.accentColor,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            note,
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: activeChar.accentColor.withOpacityCompat(0.10),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '💭 悄悄话草稿：${phone.secretThought}',
                    style: TextStyle(
                      fontSize: 12.6,
                      fontStyle: FontStyle.italic,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    onPressed: st.isRefreshingPhone
                        ? null
                        : () => innerRef
                            .read(
                              companionChatProvider(widget.characterId).notifier,
                            )
                            .refreshPhone(),
                    icon: st.isRefreshingPhone
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 17),
                    label: Text(st.isRefreshingPhone ? '正在偷看中…' : '刷新 TA 的最新动态'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _openInspirationSheet() async {
    final tokens = context.tavernTokens;
    const ideas = <String>[
      '刚忙完一件事，突然特别想听你吐槽两句',
      '猜猜我现在在吃什么好吃的？',
      '你还记得我们在酒馆里说好的那个约定吗？',
      '有点无聊，快来陪我开两把游戏！',
      '今天外面风好大，你记得多穿点别着凉',
      '发个语音哄哄我呗，今天超累的',
    ];
    final picked = await showTavernAdaptiveModal<String>(
      context: context,
      desktopMaxWidth: 440,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: tokens.glassBorder),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('💡', style: TextStyle(fontSize: 20)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '日常回复灵感',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(ctx),
                  icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final idea in ideas)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Material(
                  color: tokens.surfaceGlass.withOpacityCompat(0.75),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: tokens.glassBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.pop(ctx, idea),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              idea,
                              style: TextStyle(
                                fontSize: 13.2,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.send_rounded,
                            size: 16,
                            color: tokens.accent,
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
    );
    if (picked != null && picked.isNotEmpty) {
      await _submitText(picked);
    }
  }

  Future<void> _openPlayTogetherSheet() async {
    if (!_guardCanSend()) return;
    final tokens = context.tavernTokens;
    const games = <({String emoji, String title, String desc})>[
      (emoji: '🎮', title: '组队开黑排位', desc: '喊 TA 上号双排，顺便听 TA 碎碎念'),
      (emoji: '🃏', title: '真心话大冒险', desc: '轮流问一个平时不好意思问的问题'),
      (emoji: '🎲', title: '默契二选一', desc: '三轮快问快答测测你们有多合拍'),
      (emoji: '🧩', title: '海龟汤小推理', desc: '让 TA 出一个烧脑小谜题一起猜'),
    ];
    final picked = await showTavernAdaptiveModal<String>(
      context: context,
      desktopMaxWidth: 440,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: tokens.glassBorder),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Text('🎲', style: TextStyle(fontSize: 20)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '拉 TA 一起玩',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(ctx),
                  icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final g in games)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: tokens.surfaceGlass.withOpacityCompat(0.75),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: tokens.glassBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.pop(ctx, g.title),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Text(g.emoji, style: const TextStyle(fontSize: 22)),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  g.title,
                                  style: TextStyle(
                                    fontSize: 13.8,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                Text(
                                  g.desc,
                                  style: TextStyle(
                                    fontSize: 11.8,
                                    color: tokens.secondaryText,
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
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _showPlusTray = false;
      _peekDuringGeneration = false;
    });
    final ok = await ref
        .read(companionChatProvider(widget.characterId).notifier)
        .sendMessage(
      msgType: 'play',
      content: '一起玩「$picked」吧！',
      payload: {'gameName': picked},
    );
    if (ok && mounted) _scrollToBottom();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final preset = ref.watch(uiPreferencesProvider.select((p) => p.preset));
    final prefs = ref.watch(companionPreferencesProvider).asData?.value ??
        CompanionPreferences.defaults;
    final allChars = ref.watch(characterListProvider);
    final activeChar = allChars.firstWhere(
      (c) => c.id == widget.characterId,
      orElse: () => allChars.first,
    );
    final isSending = ref.watch(
      companionChatProvider(widget.characterId).select((s) => s.isSending),
    );
    final chatError = ref.watch(
      companionChatProvider(widget.characterId).select((s) => s.error),
    );
    final headerMeta = ref.watch(
      companionChatProvider(widget.characterId).select(
        (s) => (
          displayName: s.companion?.displayName,
          moodEmoji: s.companion?.moodEmoji,
          hasTavernMemory: s.sharedMemory.hasAnyTavernMemory,
        ),
      ),
    );
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);
    final isWide = isDesktopTavernLayout(context);

    final hideForPortrait = prefs.cinematicRevealGeneration &&
        isSending &&
        !_peekDuringGeneration;

    final portraitSource = activeChar.verticalPortraitSource ??
        activeChar.portraitAssetOrUrl ??
        TavernPortraitImage.seraphinaPortrait;
    final wideBackdropSource = activeChar.desktopWideBackdropSource ??
        preset.wallpaperAssetFor(isWide: true);

    final phoneStage = ClipRRect(
      borderRadius: BorderRadius.circular(isWide ? 28 : 0),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 全屏高清角色动态 / 静态立绘背景（静谧生成期间几乎零遮罩清晰赏立绘！）
          TavernPortraitImage(
            source: portraitSource,
            portraitType: activeChar.effectivePortraitType,
            portraitMeta: activeChar.verticalPortraitMeta,
            enableVideo: true,
            enableLive2d: false,
            interactive: false,
            maxDecodeWidth: 1920,
            alignment: const Alignment(0, -0.25),
            fallbackColors: activeChar.themeColors,
          ),
          // 柔和顶部底部护眼渐变（中间人脸完全清透无遮挡；若用户设背景遮罩为 0% 则彻底零遮罩直赏立绘）
          if (prefs.backdropDim > 0.01)
            IgnorePointer(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 360),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.22, 0.72, 1.0],
                    colors: [
                      Colors.black.withOpacityCompat(
                        (hideForPortrait ? 0.14 : 0.34) *
                            (prefs.backdropDim / 0.48).clamp(0.0, 1.4),
                      ),
                      Colors.black.withOpacityCompat(
                        (hideForPortrait ? 0.02 : 0.06) *
                            (prefs.backdropDim / 0.48).clamp(0.0, 1.4),
                      ),
                      Colors.black.withOpacityCompat(
                        (hideForPortrait ? 0.04 : 0.14) *
                            (prefs.backdropDim / 0.48).clamp(0.0, 1.4),
                      ),
                      Colors.black.withOpacityCompat(
                        (hideForPortrait ? 0.26 : 0.52) *
                            (prefs.backdropDim / 0.48).clamp(0.0, 1.4),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 2. 主前景列（顶栏胶囊 + 记忆/TA的手机悬浮标签 + 微信短气泡区 + 底部输入栏与8宫格）
          SafeArea(
            child: Column(
              children: [
                // 顶栏（精准复刻截图 1 & 3，左右图标加柔和暗底圆囊护航，确保亮色立绘下依然清晰）
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
                  child: Row(
                    children: [
                      Material(
                        color: Colors.black.withOpacityCompat(0.36),
                        shape: CircleBorder(
                          side: BorderSide(
                            color: Colors.white.withOpacityCompat(0.20),
                            width: 0.85,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: IconButton(
                          key: const Key('companion_back_btn'),
                          tooltip: '返回好友列表',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints.tightFor(
                            width: 36,
                            height: 36,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            if (context.canPop()) {
                              context.pop();
                            } else {
                              context.go('/');
                            }
                          },
                          icon: const Icon(
                            Icons.arrow_back_ios_new_rounded,
                            size: 17,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(4, 4, 10, 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacityCompat(0.90),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white.withOpacityCompat(0.65),
                                width: 0.9,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withOpacityCompat(0.16),
                                  blurRadius: 12,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TavernUserAvatar(
                                  source: activeChar.avatarMediaSource,
                                  fallbackText: activeChar.name,
                                  accentColor: activeChar.accentColor,
                                  radius: 15,
                                  enableDynamicMedia: false,
                                  useDefaultUserAvatarFallback: false,
                                ),
                                const SizedBox(width: 7),
                                Flexible(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        headerMeta.displayName ??
                                            activeChar.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w800,
                                          color: Color(0xFF1F2329),
                                        ),
                                      ),
                                      if (isSending)
                                        Text(
                                          '对方正在输入…',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: activeChar.accentColor,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  headerMeta.moodEmoji ?? '🌸',
                                  style: const TextStyle(fontSize: 14.5),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // 深夜语音电话快捷入口
                      Tooltip(
                        message: '打给 TA · 深夜语音连麦',
                        child: Material(
                          color: Colors.black.withOpacityCompat(0.38),
                          shape: CircleBorder(
                            side: BorderSide(
                              color: Colors.white.withOpacityCompat(0.20),
                              width: 0.85,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: const Key('companion_voice_call_btn'),
                            onTap: () =>
                                context.push('/companion/${activeChar.id}/call'),
                            child: Padding(
                              padding: const EdgeInsets.all(7),
                              child: Icon(
                                Icons.phone_in_talk_rounded,
                                size: 16.5,
                                color: activeChar.accentColor,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 5),
                      // 右上角一键推门进酒馆剧情按钮
                      Tooltip(
                        message: '推门进入酒馆正式剧情（记忆自动共享）',
                        child: Material(
                          color: Colors.black.withOpacityCompat(0.42),
                          shape: const StadiumBorder(),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: const Key('companion_enter_tavern_btn'),
                            onTap: () => context.push('/chat/${activeChar.id}'),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 7,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.local_bar_rounded,
                                    size: 15,
                                    color: activeChar.accentColor,
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    '进剧情',
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Material(
                        color: Colors.black.withOpacityCompat(0.36),
                        shape: CircleBorder(
                          side: BorderSide(
                            color: Colors.white.withOpacityCompat(0.20),
                            width: 0.85,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: PopupMenuButton<String>(
                          tooltip: '更多好友操作',
                          padding: EdgeInsets.zero,
                          offset: const Offset(0, 42),
                          color: Color.alphaBlend(
                            activeChar.accentColor.withOpacityCompat(
                              tokens.isDark ? 0.12 : 0.05,
                            ),
                            tokens.surfaceElevated,
                          ).withOpacityCompat(tokens.isDark ? 0.94 : 0.97),
                          surfaceTintColor: Colors.transparent,
                          elevation: 16,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(
                              color: activeChar.accentColor.withOpacityCompat(
                                tokens.isDark ? 0.42 : 0.28,
                              ),
                            ),
                          ),
                          constraints: const BoxConstraints(minWidth: 210),
                          icon: const SizedBox(
                            width: 36,
                            height: 36,
                            child: Icon(
                              Icons.more_horiz_rounded,
                              size: 20,
                              color: Colors.white,
                            ),
                          ),
                          onSelected: (v) async {
                            if (v == 'char_model_preset') {
                              final companion = ref
                                  .read(companionChatProvider(widget.characterId))
                                  .companion;
                              final saved = await showCharacterModelPresetSheet(
                                context,
                                characterId: activeChar.id,
                                characterName: activeChar.name,
                                initialPresetId: companion?.presetId ?? '',
                                initialLlmConfig:
                                    companion?.llmConfig ??
                                    const <String, dynamic>{},
                                initialVoiceId: companion?.voiceId ?? '',
                                initialVoiceReplyMode:
                                    companion?.voiceReplyMode ?? 'occasional',
                              );
                              if (saved && context.mounted) {
                                await ref
                                    .read(
                                      companionChatProvider(widget.characterId)
                                          .notifier,
                                    )
                                    .load();
                                await ref
                                    .read(companionDirectoryProvider.notifier)
                                    .refresh();
                              }
                            } else if (v == 'companion_settings') {
                              await showChatBubbleStyleStudio(
                                context,
                                companionMode: true,
                                accentColor: activeChar.accentColor,
                                previewPortraitSource: portraitSource,
                              );
                            } else if (v == 'tavern') {
                              context.push('/chat/${activeChar.id}');
                            } else if (v == 'clear') {
                              await ref
                                  .read(
                                    companionChatProvider(widget.characterId)
                                        .notifier,
                                  )
                                  .clearMessages();
                            } else if (v == 'remove') {
                              await ref
                                  .read(companionDirectoryProvider.notifier)
                                  .removeFriend(widget.characterId);
                              if (context.mounted) {
                                if (context.canPop()) {
                                  context.pop();
                                } else {
                                  context.go('/');
                                }
                              }
                            }
                          },
                          itemBuilder: (_) {
                            PopupMenuItem<String> buildMenuItem({
                              required String value,
                              required IconData icon,
                              required String label,
                              Color? tint,
                              bool isDanger = false,
                            }) {
                              final tone =
                                  isDanger ? Colors.redAccent : (tint ?? activeChar.accentColor);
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
                                      ),
                                      alignment: Alignment.center,
                                      child: Icon(icon, size: 15, color: tone),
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
                                          color: isDanger
                                              ? Colors.redAccent
                                              : tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }

                            return [
                              buildMenuItem(
                                value: 'char_model_preset',
                                icon: Icons.tune_rounded,
                                label: 'TA 的专属模型与预设',
                                tint: const Color(0xFF38BDF8),
                              ),
                              buildMenuItem(
                                value: 'companion_settings',
                                icon: Icons.palette_outlined,
                                label: '伴侣设置 · 模型与聊天外观',
                              ),
                              buildMenuItem(
                                value: 'tavern',
                                icon: Icons.local_bar_rounded,
                                label: '进入酒馆正式剧情',
                                tint: const Color(0xFF10B981),
                              ),
                              const PopupMenuDivider(height: 8),
                              buildMenuItem(
                                value: 'clear',
                                icon: Icons.cleaning_services_outlined,
                                label: '清空日常私聊记录',
                                tint: const Color(0xFFF59E0B),
                              ),
                              buildMenuItem(
                                value: 'remove',
                                icon: Icons.person_remove_outlined,
                                label: '移出好友列表（保留角色卡）',
                                isDanger: true,
                              ),
                            ];
                          },
                        ),
                      ),
                    ],
                  ),
                ),

                // 第二排悬浮轻胶囊：「记忆」「TA 的手机」与「秘密日记」（横向可滚防 360px 窄屏溢出）
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _TopGlassPill(
                          key: const Key('companion_memory_pill'),
                          emoji: '🏺',
                          label: headerMeta.hasTavernMemory
                              ? '记忆 · 已同步剧情'
                              : '记忆',
                          onTap: () => _openSharedMemorySheet(
                            activeChar,
                            ref.read(companionChatProvider(widget.characterId)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _TopGlassPill(
                          key: const Key('companion_phone_pill'),
                          emoji: '📱',
                          label: 'TA 的手机',
                          onTap: () => _openPhoneSheet(activeChar),
                        ),
                        const SizedBox(width: 8),
                        _TopGlassPill(
                          key: const Key('companion_diary_pill'),
                          emoji: '📔',
                          label: '秘密日记',
                          onTap: () => showCompanionDiarySheet(
                            context,
                            characterId: activeChar.id,
                            characterName:
                                headerMeta.displayName ?? activeChar.name,
                            accentColor: activeChar.accentColor,
                            portraitUrl: activeChar.portraitAssetOrUrl,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // 3. 中部微信气泡流（静谧生成期间整体淡出清晰赏立绘；成文后多气泡错峰优雅浮现）
                Expanded(
                  child: Stack(
                    children: [
                      AnimatedOpacity(
                        key: const Key('companion_messages_visibility_layer'),
                        opacity: hideForPortrait ? 0.0 : 1.0,
                        duration: const Duration(milliseconds: 360),
                        curve: Curves.easeInOutCubic,
                        child: IgnorePointer(
                          ignoring: hideForPortrait,
                          child: GestureDetector(
                            onTap: () {
                              FocusScope.of(context).unfocus();
                              if (_showPlusTray) {
                                setState(() => _showPlusTray = false);
                              }
                            },
                            child: Consumer(
                              builder: (context, listRef, _) {
                                final msgSlice = listRef.watch(
                                  companionChatProvider(widget.characterId).select(
                                    (s) => (
                                      isLoading: s.isLoading,
                                      messages: s.messages,
                                      newlyRevealedIds: s.newlyRevealedIds,
                                    ),
                                  ),
                                );
                                final voiceState =
                                    listRef.watch(characterVoiceProvider);
                                if (msgSlice.isLoading &&
                                    msgSlice.messages.isEmpty) {
                                  return const Center(
                                    child: CircularProgressIndicator(
                                      color: Colors.white,
                                    ),
                                  );
                                }
                                return ListView.builder(
                                  controller: _scrollCtrl,
                                  reverse: true,
                                  physics: const BouncingScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    14,
                                    8,
                                    14,
                                    14,
                                  ),
                                  itemCount: msgSlice.messages.length,
                                  itemBuilder: (context, reversedIdx) {
                                    final idx = msgSlice.messages.length -
                                        1 -
                                        reversedIdx;
                                    final msg = msgSlice.messages[idx];
                                    final revealOrder = msgSlice
                                        .newlyRevealedIds
                                        .indexOf(msg.id);
                                    final shouldAnimate =
                                        prefs.cinematicRevealGeneration &&
                                            revealOrder >= 0;
                                    return CinematicMessageReveal(
                                      key: ValueKey('cmp_msg_${msg.id}'),
                                      animate: shouldAnimate,
                                      delay: shouldAnimate
                                          ? Duration(
                                              milliseconds:
                                                  revealOrder * 140,
                                            )
                                          : Duration.zero,
                                      slideOffsetY: 14,
                                      child: RepaintBoundary(
                                        child: _CompanionMessageBubble(
                                          characterId: activeChar.id,
                                          message: msg,
                                          characterName: activeChar.name,
                                          characterAvatarSource:
                                              activeChar.avatarMediaSource,
                                          accentColor: activeChar.accentColor,
                                          bubbleStyle: prefs.bubbleStyle,
                                          isVoicePlaying: voiceState
                                              .isPlayingMessage(msg.id),
                                          onPlayVoice: (!msg.isUser &&
                                                  msg.msgType == 'text')
                                              ? () =>
                                                  voiceCtrl.toggleSpeakMessage(
                                                    messageId: msg.id,
                                                    rawText: msg.content,
                                                    character: activeChar,
                                                  )
                                              : null,
                                          onLongPress: () {
                                            final isLatestAssistant = !msg.isUser &&
                                                idx >= msgSlice.messages.lastIndexWhere((m) => m.isUser) + 1;
                                            _openMessageActions(
                                              msg,
                                              canRegenerate: isLatestAssistant && !isSending,
                                            );
                                          },
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                      if (hideForPortrait)
                        CinematicGeneratingOverlay(
                          characterName: activeChar.name,
                          accentColor: activeChar.accentColor,
                          subtitle: '正在输入回复 · 清晰欣赏立绘',
                          onPeekMessages: () =>
                              setState(() => _peekDuringGeneration = true),
                          onStop: () =>
                              setState(() => _peekDuringGeneration = true),
                        ),
                    ],
                  ),
                ),

                if (chatError != null && chatError.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xDC1C141A),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.redAccent.withOpacityCompat(0.55),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            size: 16,
                            color: Color(0xFFFCA5A5),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              chatError,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.2,
                                color: Colors.white,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (_replyingTo != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Container(
                      key: const Key('companion_reply_preview'),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacityCompat(0.56),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white.withOpacityCompat(0.18)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.reply_rounded, size: 15, color: activeChar.accentColor),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '引用 ${_replyingTo!.isUser ? "我" : activeChar.name}：${_replyingTo!.content}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontSize: 12.5),
                            ),
                          ),
                          Tooltip(
                            message: '取消引用',
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => setState(() => _replyingTo = null),
                                child: const Padding(
                                  padding: EdgeInsets.all(2),
                                  child: Icon(Icons.close_rounded, size: 16, color: Colors.white70),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                // 4. 底部悬浮输入胶囊（还原图 1 & 3）
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Color.alphaBlend(
                        activeChar.accentColor.withOpacityCompat(0.18),
                        const Color(0xCC2A1D24),
                      ),
                      borderRadius: BorderRadius.circular(26),
                      border: Border.all(
                        color: Colors.white.withOpacityCompat(0.20),
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: '查岗 · 问 TA 现在在干嘛',
                          onPressed: isSending
                              ? null
                              : () async {
                                  setState(() => _peekDuringGeneration = false);
                                  final ok = await ref
                                      .read(
                                        companionChatProvider(
                                          widget.characterId,
                                        ).notifier,
                                      )
                                      .sendMessage(msgType: 'poke');
                                  if (ok && mounted) _scrollToBottom();
                                },
                          icon: Icon(
                            Icons.call_outlined,
                            color: isSending ? Colors.white38 : Colors.white,
                            size: 21,
                          ),
                        ),
                        Expanded(
                          child: TextField(
                            key: const Key('companion_chat_input'),
                            controller: _inputCtrl,
                            focusNode: _inputFocus,
                            minLines: 1,
                            maxLines: 4,
                            style: const TextStyle(
                              fontSize: 15,
                              color: Colors.white,
                            ),
                            decoration: InputDecoration(
                              hintText: '说点什么…',
                              hintStyle: TextStyle(
                                color: Colors.white.withOpacityCompat(0.68),
                                fontSize: 14.5,
                              ),
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 9,
                                horizontal: 2,
                              ),
                            ),
                            onTap: () {
                              if (_showPlusTray) {
                                setState(() => _showPlusTray = false);
                              }
                            },
                          ),
                        ),
                        IconButton(
                          key: const Key('companion_sticker_btn'),
                          tooltip: '发送表情贴纸',
                          onPressed: isSending ? null : _openStickerSheet,
                          icon: Icon(
                            Icons.emoji_emotions_outlined,
                            color: isSending ? Colors.white38 : Colors.white,
                            size: 22,
                          ),
                        ),
                        IconButton(
                          key: const Key('companion_plus_tray_btn'),
                          tooltip: _showPlusTray ? '收起互动面板' : '展开互动工具',
                          onPressed: () {
                            FocusScope.of(context).unfocus();
                            setState(() => _showPlusTray = !_showPlusTray);
                          },
                          icon: Icon(
                            _showPlusTray
                                ? Icons.cancel_outlined
                                : Icons.add_circle_outline_rounded,
                            color: Colors.white,
                            size: 23,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Material(
                          color: isSending
                              ? Colors.white.withOpacityCompat(0.16)
                              : activeChar.accentColor,
                          shape: const CircleBorder(),
                          clipBehavior: Clip.antiAlias,
                          child: IconButton(
                            key: const Key('companion_send_btn'),
                            tooltip: '发送消息',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints.tightFor(
                              width: 36,
                              height: 36,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: isSending ? null : _submitText,
                            icon: Icon(
                              Icons.arrow_upward_rounded,
                              color: isSending ? Colors.white38 : Colors.white,
                              size: 19,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // 5. 展开式 8 宫格高定互动面板（Material 承托以完整呈现水波纹反馈）
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: _showPlusTray
                      ? Material(
                          key: const Key('companion_plus_tray_grid'),
                          color: Colors.black.withOpacityCompat(0.58),
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                            decoration: BoxDecoration(
                              border: Border(
                                top: BorderSide(
                                  color: Colors.white.withOpacityCompat(0.14),
                                ),
                              ),
                            ),
                            child: GridView.count(
                            crossAxisCount: 4,
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 10,
                            childAspectRatio: 0.96,
                            children: [
                              _TrayActionCell(
                                emoji: '📍',
                                label: '发位置',
                                bg: const Color(0xFF38BDF8),
                                onTap: _openLocationSheet,
                              ),
                              _TrayActionCell(
                                emoji: '🦊',
                                label: '表情',
                                bg: const Color(0xFFF59E0B),
                                onTap: _openStickerSheet,
                              ),
                              _TrayActionCell(
                                emoji: '🎁',
                                label: '送 TA 礼物',
                                bg: const Color(0xFFEC4899),
                                onTap: _openGiftSheet,
                              ),
                              _TrayActionCell(
                                emoji: '📱',
                                label: '掏出手机',
                                bg: const Color(0xFFA855F7),
                                onTap: () => _openPhoneSheet(activeChar),
                              ),
                              _TrayActionCell(
                                emoji: '💡',
                                label: '回复灵感',
                                bg: const Color(0xFFFACC15),
                                onTap: _openInspirationSheet,
                              ),
                              _TrayActionCell(
                                emoji: '🎲',
                                label: '一起玩',
                                bg: const Color(0xFFFB7185),
                                onTap: _openPlayTogetherSheet,
                              ),
                              _TrayActionCell(
                                emoji: '⏰',
                                label: 'TA 现在',
                                bg: const Color(0xFFF472B6),
                                onTap: () async {
                                  if (!_guardCanSend()) return;
                                  setState(() {
                                    _showPlusTray = false;
                                    _peekDuringGeneration = false;
                                  });
                                  final ok = await ref
                                      .read(
                                        companionChatProvider(
                                          widget.characterId,
                                        ).notifier,
                                      )
                                      .sendMessage(msgType: 'poke');
                                  if (ok && mounted) _scrollToBottom();
                                },
                              ),
                                _TrayActionCell(
                                  emoji: '🚪',
                                  label: '进入酒馆',
                                  bg: const Color(0xFF10B981),
                                  onTap: () =>
                                      context.push('/chat/${activeChar.id}'),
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
      ),
    );

    if (!isWide) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: phoneStage,
      );
    }

    // 桌面端 / 平板横屏高定剧场呈现：16:9 横版大背景铺底 + 中央悬浮伴侣手机舞台
    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          TavernPortraitImage(
            source: wideBackdropSource,
            enableVideo: true,
            enableLive2d: false,
            interactive: false,
            maxDecodeWidth: 2048,
            fallbackColors: activeChar.themeColors,
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withOpacityCompat(
                hideForPortrait ? 0.14 : 0.42,
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: activeChar.accentColor.withOpacityCompat(0.45),
                        width: 1.3,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacityCompat(0.42),
                          blurRadius: 36,
                          offset: const Offset(0, 14),
                        ),
                      ],
                    ),
                    child: phoneStage,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopGlassPill extends StatelessWidget {
  const _TopGlassPill({
    super.key,
    required this.emoji,
    required this.label,
    required this.onTap,
  });

  final String emoji;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withOpacityCompat(0.44),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(color: Colors.white.withOpacityCompat(0.18)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(emoji, style: const TextStyle(fontSize: 13.5)),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CompanionMessageBubble extends StatelessWidget {
  const _CompanionMessageBubble({
    required this.characterId,
    required this.message,
    required this.characterName,
    required this.characterAvatarSource,
    required this.accentColor,
    required this.bubbleStyle,
    this.isVoicePlaying = false,
    this.onPlayVoice,
    this.onLongPress,
  });

  final String characterId;
  final CompanionMessageModel message;
  final String characterName;
  final String? characterAvatarSource;
  final Color accentColor;
  final ChatBubbleCustomization bubbleStyle;
  final bool isVoicePlaying;
  final VoidCallback? onPlayVoice;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    return LayoutBuilder(
      builder: (context, box) {
        final availableWidth = (box.maxWidth - (isUser ? 0.0 : 52.0)).clamp(180.0, 1200.0);
        final maxW = (availableWidth * 0.82).clamp(200.0, 480.0);

        Widget contentWidget;
        if (message.msgType == 'sticker') {
          final stickerId =
              (message.payload['stickerId'] ?? 'shocked_fox').toString();
          contentWidget = CompanionStickerArt(stickerId: stickerId, size: 116);
        } else if (message.msgType == 'location') {
          final place =
              (message.payload['placeName'] ?? message.content).toString();
          final sub =
              (message.payload['subtitle'] ?? '分享了位置给 TA').toString();
          contentWidget = _LocationShareCard(
            placeName: place,
            subtitle: sub,
            maxWidth: maxW,
          );
        } else if (message.msgType == 'gift') {
          final giftName =
              (message.payload['giftName'] ?? message.content).toString();
          final emoji = (message.payload['giftEmoji'] ?? '🎁').toString();
          final note = (message.payload['note'] ?? '').toString();
          contentWidget = _GiftShareCard(
            giftName: giftName,
            emoji: emoji,
            note: note,
            accentColor: accentColor,
            maxWidth: maxW,
          );
        } else if (message.msgType == 'call') {
          final tokens = context.tavernTokens;
          final durLabel =
              (message.payload['durationLabel'] ?? '00:01').toString();
          final summary =
              (message.payload['summary'] ?? message.content).toString();
          contentWidget = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: Material(
              color: tokens.surfaceElevated.withValues(alpha: 0.88),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: accentColor.withValues(alpha: 0.45),
                  width: 1.1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => context.push('/companion/$characterId/call'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 11,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: accentColor.withValues(alpha: 0.18),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.phone_in_talk_rounded,
                          size: 18,
                          color: accentColor,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '📞 深夜语音通话 · $durLabel',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              summary,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.8,
                                color: tokens.secondaryText,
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
        } else if (message.msgType == 'voice') {
          final tokens = context.tavernTokens;
          final effectiveSideStyle =
              isUser ? bubbleStyle.userBubble : bubbleStyle.aiBubble;
          final look = TavernStyledBubbleContainer.resolveTextLook(
            style: effectiveSideStyle,
            companionMode: true,
            isUser: isUser,
            accentColor: accentColor,
            tokens: tokens,
          );
          final voiceTextColor =
              look.textColorOverride ?? (isUser ? Colors.white : tokens.primaryText);
          contentWidget = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: TavernStyledBubbleContainer(
              style: effectiveSideStyle,
              isUser: isUser,
              accentColor: accentColor,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: CompanionVoiceBubble(
                messageId: message.id,
                characterId: characterId,
                audioUrl: message.audioUrl,
                durationSec: message.durationSec,
                transcript: message.transcript,
                accentColor: accentColor,
                textColor: voiceTextColor,
                voiceId: (message.payload['voiceId'] ?? '').toString(),
                isUser: isUser,
              ),
            ),
          );
        } else {
          final tokens = context.tavernTokens;
          final effectiveSideStyle =
              isUser ? bubbleStyle.userBubble : bubbleStyle.aiBubble;
          final look = TavernStyledBubbleContainer.resolveTextLook(
            style: effectiveSideStyle,
            companionMode: true,
            isUser: isUser,
            accentColor: accentColor,
            tokens: tokens,
          );
          final bubble = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: TavernStyledBubbleContainer(
              style: effectiveSideStyle,
              isUser: isUser,
              accentColor: accentColor,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11.5),
              child: Text(
                message.content,
                style: TextStyle(
                  fontSize: 15.6,
                  height: 1.46,
                  fontWeight: FontWeight.w500,
                  color: look.textColorOverride ??
                      (isUser ? Colors.white : tokens.primaryText),
                  shadows: look.textShadows,
                ),
              ),
            ),
          );

          if (!isUser && message.voiceSec > 0 && onPlayVoice != null) {
            contentWidget = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: onPlayVoice,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: isVoicePlaying
                            ? accentColor.withOpacityCompat(0.92)
                            : Colors.white.withOpacityCompat(0.88),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isVoicePlaying
                              ? Colors.white.withOpacityCompat(0.35)
                              : Colors.black.withOpacityCompat(0.08),
                          width: 0.75,
                        ),
                      ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isVoicePlaying
                              ? Icons.graphic_eq_rounded
                              : Icons.play_arrow_rounded,
                          size: 14,
                          color: isVoicePlaying
                              ? Colors.white
                              : const Color(0xFF374151),
                        ),
                        const SizedBox(width: 2),
                        Text(
                          '${message.voiceSec}"',
                          style: TextStyle(
                            fontSize: 11.6,
                            fontWeight: FontWeight.w700,
                            color: isVoicePlaying
                                ? Colors.white
                                : const Color(0xFF374151),
                          ),
                        ),
                      ],
                    ),
                    ),
                  ),
                ),
                bubble,
              ],
            );
          } else {
            contentWidget = bubble;
          }
        }

        final replyTo = message.replyTo;
        final bubbleColumn = Column(
          crossAxisAlignment:
              isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (replyTo != null && (replyTo['content']?.toString().trim().isNotEmpty ?? false))
              Container(
                margin: const EdgeInsets.only(bottom: 4),
                constraints: BoxConstraints(maxWidth: maxW),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacityCompat(0.34),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '引用：${replyTo['content']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: Colors.white70),
                ),
              ),
            GestureDetector(
              onLongPress: onLongPress,
              onSecondaryTapUp: onLongPress == null
                  ? null
                  : (_) => onLongPress!(),
              child: contentWidget,
            ),
            if (isUser && message.isRead)
              Padding(
                padding: const EdgeInsets.only(top: 4, right: 2),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacityCompat(0.38),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '已读',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        );

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4.5),
          child: Row(
            mainAxisAlignment:
                isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isUser) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: TavernUserAvatar(
                    source: characterAvatarSource,
                    fallbackText: characterName,
                    accentColor: accentColor,
                    radius: 21,
                    enableDynamicMedia: false,
                    useDefaultUserAvatarFallback: false,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(child: bubbleColumn),
            ],
          ),
        );
      },
    );
  }
}

/// 精装地图位置分享卡片（复刻截图 1 同款：迷你地图网格 + 红图钉 + 地名与副标题）
class _LocationShareCard extends StatelessWidget {
  const _LocationShareCard({
    required this.placeName,
    required this.subtitle,
    required this.maxWidth,
  });

  final String placeName;
  final String subtitle;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth.clamp(220.0, 300.0)),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withOpacityCompat(0.95),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.16),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 78,
              height: 62,
              child: CustomPaint(
                painter: _MiniMapPainter(),
                child: const Center(
                  child: Icon(
                    Icons.location_on_rounded,
                    color: Color(0xFFD9463E),
                    size: 26,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 11),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  placeName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15.2,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1F2329),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.2,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }
}

class _MiniMapPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFECEFE6),
    );
    final green = Paint()..color = const Color(0xFFD4E6C5);
    canvas.drawRect(Rect.fromLTWH(4, 4, size.width * 0.34, size.height * 0.42), green);
    canvas.drawRect(
      Rect.fromLTWH(size.width * 0.62, size.height * 0.56, size.width * 0.32, size.height * 0.38),
      green,
    );
    final road = Paint()
      ..color = Colors.white
      ..strokeWidth = 3.2;
    canvas.drawLine(Offset(0, size.height * 0.54), Offset(size.width, size.height * 0.42), road);
    canvas.drawLine(Offset(size.width * 0.46, 0), Offset(size.width * 0.52, size.height), road);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _GiftShareCard extends StatelessWidget {
  const _GiftShareCard({
    required this.giftName,
    required this.emoji,
    required this.note,
    required this.accentColor,
    required this.maxWidth,
  });

  final String giftName;
  final String emoji;
  final String note;
  final Color accentColor;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth.clamp(220.0, 290.0)),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFFFFF1F5),
            accentColor.withOpacityCompat(0.22),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withOpacityCompat(0.85), width: 1.4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(emoji, style: const TextStyle(fontSize: 30)),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '送给 TA · $giftName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.8,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1F2329),
                  ),
                ),
                if (note.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.8,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TrayActionCell extends StatelessWidget {
  const _TrayActionCell({
    required this.emoji,
    required this.label,
    required this.bg,
    required this.onTap,
  });

  final String emoji;
  final String label;
  final Color bg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TavernPressScale(
      pressedScale: 0.94,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withOpacityCompat(0.95),
                  bg.withOpacityCompat(0.32),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: bg.withOpacityCompat(0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: Text(emoji, style: const TextStyle(fontSize: 25)),
          ),
          const SizedBox(height: 5),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
      ),
    );
  }
}

class _PhoneInfoRow extends StatelessWidget {
  const _PhoneInfoRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.accent,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Row(
      children: [
        Icon(icon, size: 17, color: accent),
        const SizedBox(width: 7),
        Text(
          '$label：',
          style: TextStyle(
            fontSize: 12.6,
            fontWeight: FontWeight.w700,
            color: tokens.secondaryText,
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.0,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
        ),
      ],
    );
  }
}

/// 弹窗局部 TextEditingController 安全生命周期托管器：
/// 确保控制器仅在弹窗退场动画完全结束、Widget 树真正卸载后才 dispose，彻底避免退场帧报错。
class _ScopedTextControllerBuilder extends StatefulWidget {
  const _ScopedTextControllerBuilder({
    this.initialText = '',
    required this.builder,
  });

  final String initialText;
  final Widget Function(BuildContext context, TextEditingController controller)
      builder;

  @override
  State<_ScopedTextControllerBuilder> createState() =>
      _ScopedTextControllerBuilderState();
}

class _ScopedTextControllerBuilderState
    extends State<_ScopedTextControllerBuilder> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}
