import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../characters/domain/portrait_media.dart';
import '../../chat/presentation/widgets/styled_message_bubble.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/widgets/bubble_style_studio_sheet.dart';
import '../domain/companion_models.dart';
import 'companion_group_controller.dart';
import 'companion_model_tile.dart';
import 'companion_preferences.dart';
import 'widgets/companion_voice_bubble.dart';

/// 角色手机群聊界面（支持 2-5 名角色同屏互动、@点名、回复模式切换、续聊、群聊壁纸与跨端自适应布局）
class CompanionGroupChatScreen extends ConsumerStatefulWidget {
  const CompanionGroupChatScreen({
    super.key,
    required this.groupId,
  });

  final String groupId;

  @override
  ConsumerState<CompanionGroupChatScreen> createState() =>
      _CompanionGroupChatScreenState();
}

class _CompanionGroupChatScreenState
    extends ConsumerState<CompanionGroupChatScreen> {
  final TextEditingController _inputCtrl = TextEditingController();
  late final FocusNode _inputFocus = FocusNode(onKeyEvent: _handleKeyEvent);
  final ScrollController _scrollCtrl = ScrollController();
  final Set<String> _mentionedIds = <String>{};
  CompanionGroupMessageModel? _replyingTo;

  @override
  void dispose() {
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

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _submitText() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    if (ref.read(companionGroupChatProvider(widget.groupId)).isSending) return;
    _inputCtrl.clear();
    final mentions = _mentionedIds.toList();
    final replyTarget = _replyingTo;
    setState(() {
      _mentionedIds.clear();
      _replyingTo = null;
    });
    final ok = await ref
        .read(companionGroupChatProvider(widget.groupId).notifier)
        .sendMessage(
          msgType: 'text',
          content: text,
          mentions: mentions,
          replyTo: replyTarget != null
              ? {
                  'id': replyTarget.id,
                  'speakerName':
                      replyTarget.isUser ? '我' : replyTarget.speakerName,
                  'content': replyTarget.content,
                }
              : null,
        );
    if (!mounted) return;
    if (ok) {
      _scrollToBottom();
    } else if (_inputCtrl.text.isEmpty) {
      _inputCtrl.text = text;
      _inputCtrl.selection = TextSelection.collapsed(offset: text.length);
    }
  }

  Future<void> _nudgeGroup() async {
    final ok = await ref
        .read(companionGroupChatProvider(widget.groupId).notifier)
        .nudgeGroup();
    if (ok && mounted) _scrollToBottom();
  }

  Future<void> _openBackgroundPicker(String? groupName) async {
    await showCustomBackgroundSheet(
      context,
      groupId: widget.groupId,
      groupName: groupName,
      initialScope: CustomBackgroundScope.groupChat,
    );
  }

  Future<void> _openBackgroundAndBubbleMenu(
    String? groupName,
    String bgSource,
    Color accentColor,
  ) async {
    final tokens = context.tavernTokens;
    final choice = await showTavernAdaptiveModal<String>(
      context: context,
      desktopMaxWidth: 380,
      builder: (ctx) => Material(
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: tokens.glassBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.wallpaper_rounded, color: tokens.accent),
                title: Text(
                  '更换群聊背景 / 场景壁纸',
                  style: TextStyle(
                    color: tokens.primaryText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  '支持 2K 内置场景、上传动图与遮罩浓度',
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                onTap: () => Navigator.pop(ctx, 'bg'),
              ),
              ListTile(
                leading: Icon(
                  Icons.chat_bubble_outline_rounded,
                  color: tokens.secondaryAccent,
                ),
                title: Text(
                  '自定义群聊气泡样式',
                  style: TextStyle(
                    color: tokens.primaryText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  '调整气泡质感、配色与文字风格',
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                onTap: () => Navigator.pop(ctx, 'bubble'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'bg') {
      await _openBackgroundPicker(groupName);
    } else if (choice == 'bubble') {
      await showChatBubbleStyleStudio(
        context,
        companionMode: true,
        accentColor: accentColor,
        previewPortraitSource: bgSource,
      );
    }
  }

  Future<void> _openMemberModelPicker(
    List<CompanionGroupMemberModel> members,
  ) async {
    if (members.isEmpty) return;
    final tokens = context.tavernTokens;
    final picked = await showTavernAdaptiveModal<CompanionGroupMemberModel>(
      context: context,
      desktopMaxWidth: 440,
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.tune_rounded, color: tokens.accent, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '群成员专属模型与文风预设',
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
              const SizedBox(height: 6),
              for (final m in members)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: TavernUserAvatar(
                    source: m.portraitUrl,
                    fallbackText: m.name,
                    accentColor: m.accentColor,
                    radius: 19,
                    enableDynamicMedia: false,
                    useDefaultUserAvatarFallback: false,
                  ),
                  title: Text(
                    m.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  subtitle: Text(
                    [
                      if (m.llmConfig['isCustomOverride'] == true)
                        '独立模型: ${m.llmConfig['modelId'] ?? m.llmConfig['channel'] ?? '已配置'}'
                      else
                        '模型: 跟随伴侣全局',
                      if (m.presetId.isNotEmpty) '已绑定预设' else '预设: 默认',
                      if (m.voiceReplyMode == 'always')
                        '优先语音'
                      else if (m.voiceReplyMode == 'off')
                        '仅文字'
                      else
                        '偶尔语音',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: tokens.secondaryText,
                  ),
                  onTap: () => Navigator.pop(ctx, m),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final saved = await showCharacterModelPresetSheet(
      context,
      characterId: picked.characterId,
      characterName: picked.name,
      initialPresetId: picked.presetId,
      initialLlmConfig: picked.llmConfig,
      initialVoiceId: picked.voiceId,
      initialVoiceReplyMode: picked.voiceReplyMode,
    );
    if (saved && mounted) {
      await ref.read(companionGroupChatProvider(widget.groupId).notifier).load();
    }
  }

  Future<void> _openGroupMessageActions(
    CompanionGroupMessageModel msg,
    CompanionGroupMemberModel? member,
  ) async {
    final tokens = context.tavernTokens;
    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 360,
      builder: (ctx) => Material(
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: tokens.glassBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                  msg.content.trim().isNotEmpty &&
                  msg.speakerCharacterId.isNotEmpty)
                ListTile(
                  leading: Icon(Icons.volume_up_rounded, color: tokens.accent),
                  title: Text('🔊 转语音朗读', style: TextStyle(color: tokens.primaryText)),
                  onTap: () {
                    Navigator.pop(ctx);
                    playCompanionTextAsVoice(
                      context,
                      characterId: msg.speakerCharacterId,
                      text: msg.content,
                      voiceId: member?.voiceId ?? '',
                    );
                  },
                ),
              if (msg.content.trim().isNotEmpty)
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
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openStickerSheet() async {
    if (ref.read(companionGroupChatProvider(widget.groupId)).isSending) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('群友正在回复中，请稍后再发送～'),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return;
    }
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
                      '群聊萌宠贴纸',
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
                        key: Key('group_sticker_item_${st.id}'),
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
    final mentions = _mentionedIds.toList();
    final replyTarget = _replyingTo;
    setState(() {
      _mentionedIds.clear();
      _replyingTo = null;
    });
    final ok = await ref
        .read(companionGroupChatProvider(widget.groupId).notifier)
        .sendMessage(
          msgType: 'sticker',
          content: '[${picked.label}]',
          payload: {'stickerId': picked.id, 'label': picked.label},
          mentions: mentions,
          replyTo: replyTarget == null
              ? null
              : {
                  'id': replyTarget.id,
                  'speakerName': replyTarget.isUser ? '我' : replyTarget.speakerName,
                  'content': replyTarget.content,
                },
        );
    if (ok && mounted) _scrollToBottom();
  }

  void _toggleMention(CompanionGroupMemberModel member) {
    final tag = '@${member.name} ';
    setState(() {
      if (_mentionedIds.contains(member.characterId)) {
        _mentionedIds.remove(member.characterId);
      } else {
        _mentionedIds.add(member.characterId);
        if (!_inputCtrl.text.contains('@${member.name}')) {
          _inputCtrl.text = '${_inputCtrl.text}$tag';
          _inputCtrl.selection = TextSelection.fromPosition(
            TextPosition(offset: _inputCtrl.text.length),
          );
        }
      }
    });
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final state = ref.watch(companionGroupChatProvider(widget.groupId));
    final prefs = ref.watch(companionPreferencesProvider).valueOrNull ??
        CompanionPreferences.defaults;
    final uiPrefs = ref.watch(uiPreferencesProvider);
    final group = state.group;
    final members = group?.members ?? const <CompanionGroupMemberModel>[];
    final memberMap = <String, CompanionGroupMemberModel>{
      for (final m in members) m.characterId: m,
    };
    final isWide = isDesktopTavernLayout(context);

    final customBg = uiPrefs.resolveGroupBackground(widget.groupId);
    final customMetaMap = uiPrefs.resolveGroupBackgroundMeta(widget.groupId);
    final stageBgUrl = (customBg != null && customBg.trim().isNotEmpty)
        ? customBg.trim()
        : TavernPortraitImage.moonlitTavernWallpaper;
    final stageBgType = PortraitMediaTypeExt.inferFromUrl(stageBgUrl);
    final stageBgMeta = customMetaMap != null && customMetaMap.isNotEmpty
        ? PortraitMediaMeta.fromJson(customMetaMap)
        : PortraitMediaMeta(mediaUrl: stageBgUrl);
    final dim = uiPrefs.backdropDim.clamp(0.0, 0.85);
    final dimScale = (dim / 0.48).clamp(0.0, 1.4);
    final veilBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;

    final wideOuterBg = (customBg != null && customBg.trim().isNotEmpty)
        ? customBg.trim()
        : uiPrefs.preset.wallpaperAssetFor(isWide: true);

    final stageBody = Stack(
      fit: StackFit.expand,
      children: [
        // 1. 群聊全屏场景壁纸 / 动态背景层
        RepaintBoundary(
          child: TavernPortraitImage(
            source: stageBgUrl,
            portraitType: stageBgType,
            portraitMeta: stageBgMeta,
            enableVideo: isSafeForInlineWebVideo(context, isPrimaryStage: true),
            enableLive2d: false,
            interactive: false,
            maxDecodeWidth: recommendedBackdropDecodeWidth(context),
            alignment: Alignment.center,
            fallbackColors: [tokens.scaffoldBg, tokens.surfaceElevated],
          ),
        ),

        // 2. 护眼可读性渐变遮罩（受 backdropDim 控制）
        if (dim > 0.01)
          IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.25, 0.72, 1.0],
                  colors: [
                    veilBase.withOpacityCompat((0.46 * dimScale).clamp(0.0, 0.86)),
                    veilBase.withOpacityCompat((0.20 * dimScale).clamp(0.0, 0.72)),
                    veilBase.withOpacityCompat((0.28 * dimScale).clamp(0.0, 0.80)),
                    veilBase.withOpacityCompat((0.58 * dimScale).clamp(0.0, 0.90)),
                  ],
                ),
              ),
            ),
          ),

        // 3. 主题氛围粒子特效层
        if (uiPrefs.preset.ambientEffect != ThemeAmbientEffectType.none &&
            uiPrefs.effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: uiPrefs.preset.ambientEffect,
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            particleCount: 12,
            isDark: tokens.isDark,
            level: uiPrefs.effectLevel,
          ),

        // 4. 前景主交互列
        SafeArea(
          child: Column(
            children: [
              // 顶部毛玻璃群聊导航栏
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
                  child: Row(
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/');
                          }
                        },
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 19,
                        ),
                        color: tokens.primaryText,
                      ),
                      if (members.isNotEmpty) ...[
                        const SizedBox(width: 2),
                        _GroupAvatarStack(members: members),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Text(
                                  group?.avatarEmoji ?? '✨',
                                  style: const TextStyle(fontSize: 15),
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    group?.name ?? '角色群聊',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '(${members.length})',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              state.isSending
                                  ? '群友正在热聊中…'
                                  : members.map((m) => m.name).join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: state.isSending
                                    ? tokens.accent
                                    : tokens.secondaryText,
                                fontWeight: state.isSending
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const Key('group_bg_btn'),
                        tooltip: '群聊背景',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openBackgroundPicker(group?.name),
                        icon: Icon(
                          Icons.wallpaper_rounded,
                          size: 19,
                          color: tokens.primaryText,
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: '更多群聊操作',
                        offset: const Offset(0, 42),
                        color: Color.alphaBlend(
                          tokens.accent.withOpacityCompat(
                            tokens.isDark ? 0.10 : 0.04,
                          ),
                          tokens.surfaceElevated,
                        ).withOpacityCompat(tokens.isDark ? 0.94 : 0.97),
                        surfaceTintColor: Colors.transparent,
                        elevation: 16,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(
                            color: tokens.accent.withOpacityCompat(
                              tokens.isDark ? 0.40 : 0.28,
                            ),
                          ),
                        ),
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          color: tokens.primaryText,
                        ),
                        onSelected: (v) async {
                          if (v == 'member_models') {
                            await _openMemberModelPicker(members);
                          } else if (v == 'style') {
                            await _openBackgroundAndBubbleMenu(
                              group?.name,
                              stageBgUrl,
                              tokens.accent,
                            );
                          } else if (v == 'clear') {
                            await ref
                                .read(
                                  companionGroupChatProvider(widget.groupId)
                                      .notifier,
                                )
                                .clearMessages();
                          } else if (v == 'delete') {
                            await ref
                                .read(companionGroupListProvider.notifier)
                                .deleteGroup(widget.groupId);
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
                                isDanger ? Colors.redAccent : (tint ?? tokens.accent);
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
                              value: 'member_models',
                              icon: Icons.tune_rounded,
                              label: '成员模型与预设',
                              tint: const Color(0xFF38BDF8),
                            ),
                            buildMenuItem(
                              value: 'style',
                              icon: Icons.palette_outlined,
                              label: '群聊背景与气泡',
                            ),
                            const PopupMenuDivider(height: 8),
                            buildMenuItem(
                              value: 'clear',
                              icon: Icons.cleaning_services_outlined,
                              label: '清空群聊记录',
                              tint: const Color(0xFFF59E0B),
                            ),
                            buildMenuItem(
                              value: 'delete',
                              icon: Icons.delete_outline_rounded,
                              label: '解散该群聊',
                              isDanger: true,
                            ),
                          ];
                        },
                      ),
                    ],
                  ),
                ),
              ),

              // 群聊气泡流
              Expanded(
                child: state.isLoading && state.messages.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : ListView.builder(
                        controller: _scrollCtrl,
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                        itemCount: state.messages.length,
                        itemBuilder: (_, revIdx) {
                          final msg =
                              state.messages[state.messages.length - 1 - revIdx];
                          final member = memberMap[msg.speakerCharacterId];
                          return _GroupMessageBubble(
                            message: msg,
                            member: member,
                            bubbleStyle: prefs.bubbleStyle,
                            onLongPress: () => _openGroupMessageActions(msg, member),
                          );
                        },
                      ),
              ),

              if (state.error != null && state.error!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: GlassSurface(
                    borderRadius: BorderRadius.circular(14),
                    color: tokens.surfaceElevated.withOpacityCompat(0.92),
                    borderColor: Colors.redAccent.withOpacityCompat(0.55),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: Colors.redAccent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            state.error!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.2,
                              color: tokens.primaryText,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // 回复模式 + 续聊 + @角色 快捷栏
              if (members.isNotEmpty)
                SizedBox(
                  height: 38,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      _ReplyModePill(
                        key: const Key('group_reply_mode_btn'),
                        mode: state.replyMode,
                        onSelected: (mode) => ref
                            .read(
                              companionGroupChatProvider(widget.groupId)
                                  .notifier,
                            )
                            .setReplyMode(mode),
                      ),
                      const SizedBox(width: 7),
                      _NudgePill(
                        key: const Key('group_nudge_btn'),
                        disabled: state.isSending,
                        onTap: _nudgeGroup,
                      ),
                      const SizedBox(width: 7),
                      for (var i = 0; i < members.length; i++) ...[
                        _MentionMemberPill(
                          key: Key('group_mention_${members[i].characterId}'),
                          member: members[i],
                          selected:
                              _mentionedIds.contains(members[i].characterId),
                          onTap: () => _toggleMention(members[i]),
                        ),
                        if (i < members.length - 1) const SizedBox(width: 7),
                      ],
                    ],
                  ),
                ),

              if (_replyingTo != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  child: GlassSurface(
                    borderRadius: BorderRadius.circular(14),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.reply_rounded,
                          size: 15,
                          color: tokens.accent,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '引用 ${_replyingTo!.isUser ? "我" : _replyingTo!.speakerName}：${_replyingTo!.content}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.2,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        Tooltip(
                          message: '取消引用',
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => _replyingTo = null),
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 16,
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

              // 底部毛玻璃输入栏
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(24),
                  padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('group_chat_input'),
                          controller: _inputCtrl,
                          focusNode: _inputFocus,
                          minLines: 1,
                          maxLines: 4,
                          style: TextStyle(
                            fontSize: 15.2,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            hintText: '在群里说点什么，或点上方 @角色…',
                            hintStyle: TextStyle(
                              color: tokens.secondaryText,
                              fontSize: 14,
                            ),
                            border: InputBorder.none,
                            isDense: true,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('group_sticker_btn'),
                        tooltip: '发送贴纸',
                        onPressed: state.isSending ? null : _openStickerSheet,
                        icon: Icon(
                          Icons.emoji_emotions_outlined,
                          color: tokens.secondaryText,
                          size: 22,
                        ),
                      ),
                      IconButton(
                        key: const Key('group_send_btn'),
                        tooltip: '发送',
                        onPressed: state.isSending ? null : _submitText,
                        icon: Icon(
                          Icons.send_rounded,
                          color: state.isSending
                              ? tokens.secondaryText
                              : tokens.accent,
                          size: 21,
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
    );

    if (!isWide) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: stageBody,
      );
    }

    // 桌面端 / 平板横屏：16:9 宽屏背景铺底 + 中央悬浮群聊舞台
    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          TavernPortraitImage(
            source: wideOuterBg,
            enableVideo: isSafeForInlineWebVideo(context, isPrimaryStage: false),
            enableLive2d: false,
            interactive: false,
            maxDecodeWidth: 2048,
            fallbackColors: [tokens.scaffoldBg, tokens.surfaceElevated],
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withOpacityCompat(0.42),
            ),
          ),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: tokens.glassBorder),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacityCompat(0.28),
                        blurRadius: 28,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: stageBody,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupAvatarStack extends StatelessWidget {
  const _GroupAvatarStack({required this.members});

  final List<CompanionGroupMemberModel> members;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 420;
    final maxVisible = compact ? 3 : 4;
    final visible = members.take(maxVisible).toList();
    final extraCount = members.length - visible.length;
    final double radius = compact ? 12.0 : 13.5;
    final double borderW = 1.6;
    final double itemSize = radius * 2 + borderW * 2;
    final double step = compact ? 15.5 : 18.5;
    final int slotCount = visible.length + (extraCount > 0 ? 1 : 0);
    final double width = itemSize + (slotCount - 1) * step;

    return SizedBox(
      width: width,
      height: itemSize + 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = 0; i < visible.length; i++)
            Positioned(
              left: i * step,
              top: 1,
              child: Container(
                width: itemSize,
                height: itemSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.92),
                    width: borderW,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.22),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: TavernUserAvatar(
                  source: visible[i].portraitUrl,
                  fallbackText: visible[i].name,
                  accentColor: visible[i].accentColor,
                  radius: radius,
                  enableDynamicMedia: false,
                  useDefaultUserAvatarFallback: false,
                ),
              ),
            ),
          if (extraCount > 0)
            Positioned(
              left: visible.length * step,
              top: 1,
              child: Container(
                width: itemSize,
                height: itemSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.black.withValues(alpha: 0.62),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.92),
                    width: borderW,
                  ),
                ),
                child: Text(
                  '+$extraCount',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ReplyModePill extends StatelessWidget {
  const _ReplyModePill({
    super.key,
    required this.mode,
    required this.onSelected,
  });

  final CompanionGroupReplyMode mode;
  final ValueChanged<CompanionGroupReplyMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return PopupMenuButton<CompanionGroupReplyMode>(
      tooltip: '切换群聊回复模式',
      initialValue: mode,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final m in CompanionGroupReplyMode.values)
          PopupMenuItem(
            value: m,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  m == mode ? '✓ ${m.label}' : m.label,
                  style: TextStyle(
                    fontWeight: m == mode ? FontWeight.w800 : FontWeight.w600,
                    color: m == mode ? tokens.accent : tokens.primaryText,
                  ),
                ),
                Text(
                  m.description,
                  style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
                ),
              ],
            ),
          ),
      ],
      child: GlassSurface(
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.tune_rounded, size: 14, color: tokens.accent),
            const SizedBox(width: 4),
            Text(
              mode.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: tokens.secondaryText,
            ),
          ],
        ),
      ),
    );
  }
}

class _NudgePill extends StatelessWidget {
  const _NudgePill({
    super.key,
    required this.disabled,
    required this.onTap,
  });

  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return MouseRegion(
      cursor: disabled ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: TavernPressScale(
        enabled: !disabled,
        pressedScale: 0.95,
        child: GestureDetector(
          onTap: disabled ? null : onTap,
          child: GlassSurface(
            borderRadius: BorderRadius.circular(999),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 14,
                  color: disabled ? tokens.secondaryText : tokens.secondaryAccent,
                ),
                const SizedBox(width: 4),
                Text(
                  '让TA们继续聊',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: disabled ? tokens.secondaryText : tokens.primaryText,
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

class _MentionMemberPill extends StatelessWidget {
  const _MentionMemberPill({
    super.key,
    required this.member,
    required this.selected,
    required this.onTap,
  });

  final CompanionGroupMemberModel member;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final tint = member.accentColor;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: TavernPressScale(
        pressedScale: 0.95,
        child: GestureDetector(
          onTap: onTap,
          child: GlassSurface(
            borderRadius: BorderRadius.circular(999),
            color: selected ? tint.withOpacityCompat(0.24) : null,
            borderColor: selected ? tint : tokens.glassBorder,
            padding: const EdgeInsets.fromLTRB(5, 4, 10, 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TavernUserAvatar(
                  source: member.portraitUrl,
                  fallbackText: member.name,
                  accentColor: tint,
                  radius: 9,
                  enableDynamicMedia: false,
                  useDefaultUserAvatarFallback: false,
                ),
                const SizedBox(width: 5),
                Text(
                  '@${member.name}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color: selected ? tint : tokens.primaryText,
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

class _GroupMessageBubble extends StatelessWidget {
  const _GroupMessageBubble({
    required this.message,
    required this.member,
    required this.bubbleStyle,
    this.onLongPress,
  });

  final CompanionGroupMessageModel message;
  final CompanionGroupMemberModel? member;
  final ChatBubbleCustomization bubbleStyle;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    final tokens = context.tavernTokens;
    final accent = member?.accentColor ?? tokens.accent;
    final speakerName =
        member?.name ?? (message.speakerName.isNotEmpty ? message.speakerName : '群友');

    return LayoutBuilder(
      builder: (context, box) {
        final avail = (box.maxWidth - (isUser ? 0.0 : 52.0)).clamp(180.0, 1200.0);
        final maxW = (avail * 0.82).clamp(200.0, 480.0);

        Widget content;
        if (message.msgType == 'sticker') {
          final stickerId =
              (message.payload['stickerId'] ?? 'shocked_fox').toString();
          content = CompanionStickerArt(stickerId: stickerId, size: 116);
        } else if (message.msgType == 'voice') {
          final effectiveStyle =
              isUser ? bubbleStyle.userBubble : bubbleStyle.aiBubble;
          final look = TavernStyledBubbleContainer.resolveTextLook(
            style: effectiveStyle,
            companionMode: true,
            isUser: isUser,
            accentColor: accent,
            tokens: tokens,
          );
          final voiceTextColor =
              look.textColorOverride ?? (isUser ? Colors.white : tokens.primaryText);
          content = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: TavernStyledBubbleContainer(
              style: effectiveStyle,
              isUser: isUser,
              accentColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: CompanionVoiceBubble(
                messageId: message.id,
                characterId: message.speakerCharacterId.isNotEmpty
                    ? message.speakerCharacterId
                    : (member?.characterId ?? ''),
                audioUrl: message.audioUrl,
                durationSec: message.durationSec,
                transcript: message.transcript,
                accentColor: accent,
                textColor: voiceTextColor,
                voiceId: (message.payload['voiceId'] ?? member?.voiceId ?? '')
                    .toString(),
                isUser: isUser,
              ),
            ),
          );
        } else {
          final effectiveStyle =
              isUser ? bubbleStyle.userBubble : bubbleStyle.aiBubble;
          final look = TavernStyledBubbleContainer.resolveTextLook(
            style: effectiveStyle,
            companionMode: true,
            isUser: isUser,
            accentColor: accent,
            tokens: tokens,
          );
          content = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: TavernStyledBubbleContainer(
              style: effectiveStyle,
              isUser: isUser,
              accentColor: accent,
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
        }

        final replyTo = message.replyTo;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            mainAxisAlignment:
                isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isUser) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: TavernUserAvatar(
                    source: member?.portraitUrl,
                    fallbackText: speakerName,
                    accentColor: accent,
                    radius: 21,
                    enableDynamicMedia: false,
                    useDefaultUserAvatarFallback: false,
                  ),
                ),
                const SizedBox(width: 9),
              ],
              Flexible(
                child: Column(
                  crossAxisAlignment:
                      isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isUser)
                      Padding(
                        padding: const EdgeInsets.only(left: 2, bottom: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: accent.withOpacityCompat(0.55),
                                    blurRadius: 4,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                speakerName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.6,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.isDark
                                      ? Colors.white.withOpacityCompat(0.95)
                                      : tokens.primaryText,
                                  shadows: tokens.isDark
                                      ? const [
                                          Shadow(
                                            blurRadius: 6,
                                            color: Color(0xCC000000),
                                            offset: Offset(0, 1),
                                          ),
                                        ]
                                      : [
                                          Shadow(
                                            blurRadius: 6,
                                            color: tokens.scaffoldBg
                                                .withOpacityCompat(0.95),
                                          ),
                                        ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (replyTo != null &&
                        (replyTo['content']?.toString().trim().isNotEmpty ??
                            false))
                      Container(
                        margin: const EdgeInsets.only(bottom: 5),
                        constraints: BoxConstraints(maxWidth: maxW),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.surfaceGlass,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '引用 ${replyTo['speakerName'] ?? ''}：${replyTo['content']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                    GestureDetector(
                      onLongPress: onLongPress,
                      onSecondaryTapUp: onLongPress == null
                          ? null
                          : (_) => onLongPress!(),
                      child: content,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
