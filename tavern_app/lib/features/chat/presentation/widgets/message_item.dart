import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../../../core/audio/voice_service.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../characters/domain/portrait_media.dart';
import '../../../image_gen/domain/image_gen_models.dart';
import '../../../image_gen/presentation/image_gen_studio_widgets.dart';
import '../../domain/chat_message.dart';
import '../chat_controller.dart';
import 'character_voice_sheet.dart';
import 'chat_inspiration_and_lore_sheets.dart';
import 'context_compiler_and_state_sheets.dart';
import 'preset_choice_card.dart';
import 'rich_rp_text.dart';
import 'status_bar_card.dart';
import 'styled_message_bubble.dart';

/// 单条聊天消息组件（同时支持 RP 富文本、可播放动态声波语音气泡与角色情感台词有声演绎）
class ChatMessageItem extends StatelessWidget {
  const ChatMessageItem({
    super.key,
    required this.message,
    required this.characterName,
    this.characterPortrait,
    this.characterPortraitType,
    this.characterPortraitMeta,
    this.enableDynamicCharacterAvatar = true,
    this.userName,
    this.userAvatar,
    required this.accentColor,
    required this.isLatestAssistant,
    this.isGenerating = false,
    required this.prefs,
    required this.onSwipeBranch,
    required this.onRegenerate,
    required this.onEdit,
    required this.onDelete,
    this.onPlayVoice,
    this.onPeekInnerThought,
    this.onCreatePolaroid,
    this.onCreateQuotePoster,
    this.onGenerateIllustration,
    this.onContinueMessage,
    this.isGeneratingIllustration = false,
    this.illustrationStageText = '',
    this.illustrationError,
    this.onRetryIllustrationDirect,
    this.onEditPromptRetryIllustration,
    this.onDismissIllustrationError,
    this.onRegenerateIllustration,
    this.onUseIllustrationAsBackground,
    this.onDeleteIllustration,
    this.isVoiceLoading = false,
    this.isVoicePlaying = false,
    this.voiceEmotionLabel = '',
    this.streamingPatchListenable,
    this.isBookmarked = false,
    this.onToggleBookmark,
    this.onCreateCheckpoint,
    this.onForkWorldline,
    this.onOpenStoryState,
    this.onToggleCleanDraft,
    this.isSearchHighlighted = false,
    this.onSelectPresetChoice,
    this.onFillPresetChoice,
    this.showAffinity = true,
  });

  final ChatMessage message;
  final String characterName;
  final String? characterPortrait;
  final PortraitMediaType? characterPortraitType;
  final PortraitMediaMeta? characterPortraitMeta;
  final bool enableDynamicCharacterAvatar;
  final String? userName;
  final String? userAvatar;
  final Color accentColor;
  final bool isLatestAssistant;
  final bool isGenerating;
  final UiPreferences prefs;
  final ValueChanged<int> onSwipeBranch;
  final VoidCallback onRegenerate;
  final ValueChanged<String> onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onPlayVoice;
  final VoidCallback? onPeekInnerThought;
  final VoidCallback? onCreatePolaroid;
  final VoidCallback? onCreateQuotePoster;
  final VoidCallback? onGenerateIllustration;
  final VoidCallback? onContinueMessage;
  final bool isGeneratingIllustration;
  final String illustrationStageText;
  final String? illustrationError;
  final VoidCallback? onRetryIllustrationDirect;
  final VoidCallback? onEditPromptRetryIllustration;
  final VoidCallback? onDismissIllustrationError;
  final ValueChanged<MessageIllustrationItem>? onRegenerateIllustration;
  final ValueChanged<String>? onUseIllustrationAsBackground;
  final ValueChanged<MessageIllustrationItem>? onDeleteIllustration;
  final bool isVoiceLoading;
  final bool isVoicePlaying;
  final String voiceEmotionLabel;
  final ValueListenable<StreamingMessagePatch?>? streamingPatchListenable;
  final bool showAffinity;
  final bool isBookmarked;
  final VoidCallback? onToggleBookmark;
  final VoidCallback? onCreateCheckpoint;
  final VoidCallback? onForkWorldline;
  final VoidCallback? onOpenStoryState;
  final Future<bool> Function(bool restore)? onToggleCleanDraft;
  final bool isSearchHighlighted;
  final ValueChanged<String>? onSelectPresetChoice;
  final ValueChanged<String>? onFillPresetChoice;

  String get _effectiveSpeakerName =>
      (message.speakerName != null && message.speakerName!.trim().isNotEmpty)
          ? message.speakerName!.trim()
          : characterName;

  String? get _effectiveSpeakerPortrait =>
      (message.speakerAvatar != null &&
              message.speakerAvatar!.trim().isNotEmpty)
          ? message.speakerAvatar!.trim()
          : characterPortrait;

  Color get _effectiveSpeakerAccent {
    final hex = message.speakerAccentHex?.trim() ?? '';
    if (hex.startsWith('#') && (hex.length == 7 || hex.length == 9)) {
      final parsed = int.tryParse(
        hex.length == 7 ? 'FF${hex.substring(1)}' : hex.substring(1),
        radix: 16,
      );
      if (parsed != null) return Color(parsed);
    }
    return accentColor;
  }

  Widget _buildRichText({
    required String text,
    required double fontSize,
    required double lineHeight,
    required bool isStreaming,
    bool isUserMessage = false,
    TavernFontPreset? globalFontPreset,
    RpTextStyleConfig? proseStyle,
    RpTextStyleConfig? dialogueStyle,
    RpTextStyleConfig? thoughtStyle,
    Color? bubbleTextColorOverride,
    List<Shadow>? bubbleTextShadows,
  }) {
    Widget buildFor(String resolvedText) => RichRpText(
          key: ValueKey('rp_${message.id}_${message.activeBranchIndex}'),
          text: resolvedText,
          fontSize: fontSize,
          lineHeight: lineHeight,
          isStreaming: isStreaming,
          isUserMessage: isUserMessage,
          globalFontPreset: globalFontPreset,
          proseStyle: proseStyle,
          dialogueStyle: dialogueStyle,
          thoughtStyle: thoughtStyle,
          bubbleTextColorOverride: bubbleTextColorOverride,
          bubbleTextShadows: bubbleTextShadows,
        );
    final listenable = streamingPatchListenable;
    if (!isStreaming || !message.isStreaming || listenable == null) {
      return buildFor(text);
    }
    return RepaintBoundary(
      child: ValueListenableBuilder<StreamingMessagePatch?>(
        valueListenable: listenable,
        builder: (_, patch, __) {
          final active = patch != null &&
              patch.messageId == message.id &&
              patch.branchIndex == message.activeBranchIndex;
          return buildFor(active ? patch.content : text);
        },
      ),
    );
  }

  Future<void> _showDesktopContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    if (message.isStreaming) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final tokens = context.tavernTokens;
    final tone = _effectiveSpeakerAccent;

    PopupMenuItem<String> buildMenuItem({
      required String value,
      required IconData icon,
      required String label,
      Color? iconTint,
      bool isDanger = false,
    }) {
      final resolvedTint = isDanger ? Colors.redAccent : (iconTint ?? tone);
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
                color: resolvedTint.withOpacityCompat(
                  tokens.isDark ? 0.16 : 0.11,
                ),
                borderRadius: BorderRadius.circular(7),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 15, color: resolvedTint),
            ),
            const SizedBox(width: 9),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: FontWeight.w500,
                  color: isDanger ? Colors.redAccent : tokens.primaryText,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      color: Color.alphaBlend(
        tone.withOpacityCompat(tokens.isDark ? 0.11 : 0.04),
        tokens.surfaceElevated,
      ).withOpacityCompat(tokens.isDark ? 0.94 : 0.97),
      surfaceTintColor: Colors.transparent,
      elevation: 16,
      shadowColor: Colors.black.withOpacityCompat(tokens.isDark ? 0.52 : 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: tone.withOpacityCompat(tokens.isDark ? 0.38 : 0.26),
        ),
      ),
      items: [
        buildMenuItem(
          value: 'copy',
          icon: Icons.content_copy_rounded,
          label: '复制此段正文',
        ),
        if (onPlayVoice != null)
          buildMenuItem(
            value: 'voice',
            icon: isVoicePlaying
                ? Icons.stop_circle_outlined
                : Icons.record_voice_over_rounded,
            label: isVoicePlaying ? '停止朗读此段' : '朗读此段台词',
          ),
        if (onPeekInnerThought != null && message.role == MessageRole.assistant)
          buildMenuItem(
            value: 'inner_thought',
            icon: Icons.psychology_alt_rounded,
            label: '🔮 偷看 TA 此刻心声',
          ),
        if (onCreatePolaroid != null && !message.isVoice)
          buildMenuItem(
            value: 'polaroid',
            icon: Icons.camera_alt_rounded,
            label: '📸 定格为心动拍立得',
          ),
        if (onCreateQuotePoster != null && !message.isVoice)
          buildMenuItem(
            value: 'quote_poster',
            icon: Icons.auto_awesome_mosaic_rounded,
            label: '🖼️ 生成名场面金句卡片',
            iconTint: const Color(0xFFEC4899),
          ),
        if (onGenerateIllustration != null && !message.isVoice)
          buildMenuItem(
            value: 'story_cg',
            icon: Icons.brush_rounded,
            label: '🎨 为此幕画剧情插画 (AI 生图)',
            iconTint: const Color(0xFF8B5CF6),
          ),
        if (onToggleBookmark != null)
          buildMenuItem(
            value: 'bookmark',
            icon: isBookmarked
                ? Icons.bookmark_remove_rounded
                : Icons.bookmark_add_outlined,
            label: isBookmarked ? '取消金句收藏' : '收藏到金句书签',
            iconTint: const Color(0xFFF59E0B),
          ),
        if (onCreateCheckpoint != null && !isGenerating)
          buildMenuItem(
            value: 'checkpoint',
            icon: Icons.flag_outlined,
            label: '在此楼层创建剧情存档',
            iconTint: const Color(0xFF10B981),
          ),
        if (onForkWorldline != null && !isGenerating)
          buildMenuItem(
            value: 'fork_worldline',
            icon: Icons.call_split_rounded,
            label: '从此楼层分叉平行世界线',
            iconTint: const Color(0xFF38BDF8),
          ),
        if (!isGenerating)
          buildMenuItem(
            value: 'edit',
            icon: Icons.edit_outlined,
            label: '编辑此条消息',
          ),
        if (message.role == MessageRole.assistant &&
            !message.isStreaming &&
            !message.isVoice &&
            !isGenerating &&
            onContinueMessage != null)
          buildMenuItem(
            value: 'continue',
            icon: Icons.edit_road_rounded,
            label: '✍️ 续写这一段（接续下文）',
            iconTint: const Color(0xFF10B981),
          ),
        if (isLatestAssistant && !isGenerating)
          buildMenuItem(
            value: 'regen',
            icon: Icons.refresh_rounded,
            label: '🔄 重写此条回复（新分支）',
            iconTint: const Color(0xFFA855F7),
          ),
        if (!isGenerating) ...[
          const PopupMenuDivider(height: 8),
          buildMenuItem(
            value: 'delete',
            icon: Icons.delete_outline_rounded,
            label: '删除此条消息',
            isDanger: true,
          ),
        ],
      ],
    );
    if (!context.mounted || selected == null) return;
    switch (selected) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: _resolveVisibleContent()));
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已复制此段内容')),
          );
        }
        break;
      case 'voice':
        onPlayVoice?.call();
        break;
      case 'inner_thought':
        onPeekInnerThought?.call();
        break;
      case 'polaroid':
        onCreatePolaroid?.call();
        break;
      case 'quote_poster':
        onCreateQuotePoster?.call();
        break;
      case 'story_cg':
        onGenerateIllustration?.call();
        break;
      case 'bookmark':
        onToggleBookmark?.call();
        break;
      case 'checkpoint':
        onCreateCheckpoint?.call();
        break;
      case 'fork_worldline':
        onForkWorldline?.call();
        break;
      case 'edit':
        _showEditDialog(context);
        break;
      case 'continue':
        onContinueMessage?.call();
        break;
      case 'regen':
        onRegenerate();
        break;
      case 'delete':
        onDelete();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == MessageRole.user;

    Widget content = prefs.readingMode == ReadingMode.immersive
        ? _buildImmersiveLayout(context, isUser)
        : _buildBubbleLayout(context, isUser);

    if (isSearchHighlighted || isBookmarked) {
      content = AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isSearchHighlighted
                ? const Color(0xFFF59E0B)
                : accentColor.withValues(alpha: 0.48),
            width: isSearchHighlighted ? 1.8 : 1.0,
          ),
          color: isSearchHighlighted
              ? const Color(0xFFF59E0B).withValues(alpha: 0.08)
              : null,
        ),
        child: content,
      );
    }

    if (isLatestAssistant &&
        !message.isStreaming &&
        !isGenerating &&
        message.branchCount > 1) {
      // 仅在多分支且非生成态下响应明确水平划动切换已有分支；
      // 彻底禁止斜向滚动/左滑末尾静默触发 onRegenerate，防止流式阅读过程中误触重生成。
      content = _SafeBranchSwipeDetector(
        canSwipeNext: message.activeBranchIndex < message.branchCount - 1,
        canSwipePrev: message.activeBranchIndex > 0,
        onSwipeBranch: onSwipeBranch,
        onLongPress: () => _showActionSheet(context),
        onSecondaryTapUp: (d) =>
            _showDesktopContextMenu(context, d.globalPosition),
        child: content,
      );
    } else {
      content = GestureDetector(
        onLongPress: () => _showActionSheet(context),
        onSecondaryTapUp: (d) => _showDesktopContextMenu(context, d.globalPosition),
        child: content,
      );
    }

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: content,
      ),
    );
  }

  Widget _buildImmersiveLayout(BuildContext context, bool isUser) {
    final tokens = context.tavernTokens;

    if (isUser) {
      final userBubbleStyle = prefs.bubbleStyle.userBubble;
      final userLook = TavernStyledBubbleContainer.resolveTextLook(
        style: userBubbleStyle,
        isUser: true,
        accentColor: _effectiveSpeakerAccent,
        tokens: tokens,
      );
      return Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth:
                (MediaQuery.sizeOf(context).width * 0.80).clamp(240.0, 560.0),
          ),
          child: TavernStyledBubbleContainer(
            key: Key('styled_user_bubble_${message.id}'),
            style: userBubbleStyle,
            isUser: true,
            accentColor: _effectiveSpeakerAccent,
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
            child: message.isVoice
                ? _VoiceMessageBubbleBody(message: message)
                : _buildRichText(
                    text: message.content,
                    fontSize: prefs.fontSize,
                    lineHeight: prefs.lineHeight,
                    isStreaming: false,
                    isUserMessage: true,
                    bubbleTextColorOverride: userLook.textColorOverride,
                    bubbleTextShadows: userLook.textShadows,
                  ),
          ),
        ),
      );
    }

    final aiBubbleStyle = prefs.bubbleStyle.aiBubble;
    final aiLook = TavernStyledBubbleContainer.resolveTextLook(
      style: aiBubbleStyle,
      isUser: false,
      accentColor: _effectiveSpeakerAccent,
      tokens: tokens,
    );
    return TavernStyledBubbleContainer(
      key: Key('styled_ai_bubble_${message.id}'),
      style: aiBubbleStyle,
      isUser: false,
      accentColor: _effectiveSpeakerAccent,
      immersiveCard: true,
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _effectiveSpeakerAccent,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  _effectiveSpeakerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isDesktopTavernLayout(context) ? 14.5 : 13.0,
                    fontWeight: FontWeight.w700,
                    color: _effectiveSpeakerAccent,
                    letterSpacing: 0.3,
                    shadows: aiLook.textShadows,
                  ),
                ),
              ),
              if (!message.isStreaming &&
                  !message.isVoice &&
                  message.content.trim().isNotEmpty &&
                  onPlayVoice != null) ...[
                CharacterVoicePlayPill(
                  key: Key('message_voice_play_${message.id}'),
                  accentColor: accentColor,
                  isLoading: isVoiceLoading,
                  isPlaying: isVoicePlaying,
                  emotionLabel: voiceEmotionLabel,
                  onTap: onPlayVoice!,
                ),
                if (isLatestAssistant) const SizedBox(width: 6),
              ],
              if (isLatestAssistant && !message.isStreaming && !isGenerating)
                _BranchIndicator(
                  activeIndex: message.activeBranchIndex,
                  total: message.branchCount,
                  onPrev: () => onSwipeBranch(-1),
                  onNextBranch: () => onSwipeBranch(1),
                  onRegenerate: onRegenerate,
                ),
            ],
          ),
          const SizedBox(height: 9),
          _buildRichText(
            text: message.content,
            fontSize: prefs.proseStyle.fontSize,
            lineHeight: prefs.lineHeight,
            isStreaming: message.isStreaming,
            globalFontPreset: prefs.fontPreset,
            proseStyle: prefs.proseStyle,
            dialogueStyle: prefs.dialogueStyle,
            thoughtStyle: prefs.thoughtStyle,
            bubbleTextColorOverride: aiLook.textColorOverride,
            bubbleTextShadows: aiLook.textShadows,
          ),
          ClipRect(
            child: AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.statusData != null && !message.isStreaming)
                    StatusBarCard(
                      key: ValueKey('status_imm_${message.id}'),
                      status: message.statusData!,
                      accentColor: accentColor,
                      blur: prefs.glassBlur,
                      showAffinity: showAffinity,
                    ),
                  if (!message.isStreaming &&
                      (message.illustrations.isNotEmpty ||
                          isGeneratingIllustration ||
                          (illustrationError != null &&
                              illustrationError!.trim().isNotEmpty)))
                    MessageIllustrationsGallery(
                      illustrations: message.illustrations,
                      accentColor: accentColor,
                      isGenerating: isGeneratingIllustration,
                      stageText: illustrationStageText,
                      failedError: illustrationError,
                      onRetryDirect:
                          onRetryIllustrationDirect ?? onGenerateIllustration,
                      onEditPromptRetry: onEditPromptRetryIllustration ??
                          onGenerateIllustration,
                      onDismissError: onDismissIllustrationError,
                      onRegenerateWithPrompt: onRegenerateIllustration,
                      onUseAsBackground: onUseIllustrationAsBackground,
                      onDeleteIllustration: onDeleteIllustration,
                    ),
                  if (!message.isStreaming)
                    ..._buildPresetChoiceCards(),
                  if (!message.isStreaming &&
                      (onPeekInnerThought != null ||
                          onGenerateIllustration != null ||
                          (message.pluginCleanReport?.shouldShowBadge ?? false) ||
                          message.worldbookHits.isNotEmpty ||
                          message.memoryHits.isNotEmpty ||
                          message.storyStateDiff.isNotEmpty ||
                          message.isHidden))
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (!message.isVoice &&
                              message.content.trim().isNotEmpty &&
                              onPeekInnerThought != null)
                            _InnerThoughtQuickPill(
                              key: Key('message_inner_thought_${message.id}'),
                              accentColor: accentColor,
                              onTap: onPeekInnerThought!,
                              compact: true,
                            ),
                          if (!message.isVoice &&
                              message.content.trim().isNotEmpty &&
                              onGenerateIllustration != null)
                            _IllustrationQuickPill(
                              key: Key('message_illustration_pill_${message.id}'),
                              accentColor: accentColor,
                              isGenerating: isGeneratingIllustration,
                              hasError: illustrationError != null &&
                                  illustrationError!.trim().isNotEmpty,
                              hasIllustrations: message.illustrations.isNotEmpty,
                              onTap: (illustrationError != null &&
                                      illustrationError!.trim().isNotEmpty)
                                  ? (onRetryIllustrationDirect ??
                                      onGenerateIllustration!)
                                  : onGenerateIllustration!,
                              compact: true,
                            ),
                          if (message.pluginCleanReport?.shouldShowBadge ??
                              false)
                            _PluginCleanReportPill(
                              key: Key(
                                'message_plugin_clean_pill_${message.id}',
                              ),
                              report: message.pluginCleanReport!,
                              accentColor: _effectiveSpeakerAccent,
                              compact: true,
                              onTap: () => showPluginCleanReportDialog(
                                context,
                                report: message.pluginCleanReport!,
                                accentColor: _effectiveSpeakerAccent,
                                onToggleDraft: onToggleCleanDraft,
                              ),
                            ),
                          if (message.worldbookHits.isNotEmpty)
                            WorldbookHitsBadge(
                              hits: message.worldbookHits,
                              accentColor: _effectiveSpeakerAccent,
                              onTap: () => showWorldbookHitsDialog(
                                context,
                                hits: message.worldbookHits,
                                accentColor: _effectiveSpeakerAccent,
                              ),
                            ),
                          if (message.memoryHits.isNotEmpty)
                            MemoryHitsBadge(
                              hits: message.memoryHits,
                              accentColor: _effectiveSpeakerAccent,
                              onTap: () => showMemoryHitsDialog(
                                context,
                                hits: message.memoryHits,
                                accentColor: _effectiveSpeakerAccent,
                              ),
                            ),
                          if (message.storyStateDiff.isNotEmpty)
                            StoryStateDiffBadge(
                              diffs: message.storyStateDiff,
                              accentColor: _effectiveSpeakerAccent,
                              onTap: onOpenStoryState,
                            ),
                          if (message.isHidden)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.blueGrey.withOpacityCompat(0.18),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: Colors.blueGrey.withOpacityCompat(0.35),
                                ),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.compress_rounded,
                                    size: 12.5,
                                    color: Colors.blueGrey,
                                  ),
                                  SizedBox(width: 4),
                                  Text(
                                    '已压缩入记忆',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.blueGrey,
                                    ),
                                  ),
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
        ],
      ),
    );
  }

  List<Widget> _buildPresetChoiceCards() {
    if (message.role != MessageRole.assistant ||
        message.isStreaming ||
        message.isVoice) {
      return const <Widget>[];
    }
    final blocks =
        PresetChoiceParser.extract(message.content, isStreaming: false).blocks;
    if (blocks.isEmpty) return const <Widget>[];
    return [
      for (var i = 0; i < blocks.length; i++)
        PresetChoiceCard(
          key: ValueKey('preset_choices_${message.id}_$i'),
          block: blocks[i],
          accentColor: _effectiveSpeakerAccent,
          initiallyExpanded: isLatestAssistant,
          isInteractive: isLatestAssistant,
          isGenerating: isGenerating,
          onSendChoice: onSelectPresetChoice,
          onFillChoice: onFillPresetChoice,
        ),
    ];
  }

  String _resolveVisibleContent() {
    final listenable = streamingPatchListenable;
    if (message.isStreaming && listenable != null) {
      final patch = listenable.value;
      if (patch != null &&
          patch.messageId == message.id &&
          patch.branchIndex == message.activeBranchIndex) {
        return PresetChoiceParser.stripChoiceBlocks(patch.content);
      }
    }
    return PresetChoiceParser.stripChoiceBlocks(message.content);
  }

  Widget _buildBubbleLayout(BuildContext context, bool isUser) {
    final tokens = context.tavernTokens;
    final compactLayout = isCompactDesktopLayout(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final colWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        // 依据当前聊天列实际宽度计算气泡上限（不再盲目乘整屏宽，兼顾三栏/两栏平板横屏与竖屏）
        final maxBubbleWidth = TavernAdaptiveMetrics.chatBubbleMaxWidth(
          colWidth,
          compact: compactLayout,
        );

        return Row(
          mainAxisAlignment:
              isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isUser) ...[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: TavernUserAvatar(
                  source: _effectiveSpeakerPortrait,
                  portraitType: message.speakerAvatar != null &&
                          message.speakerAvatar!.isNotEmpty
                      ? null
                      : characterPortraitType,
                  portraitMeta: message.speakerAvatar != null &&
                          message.speakerAvatar!.isNotEmpty
                      ? null
                      : characterPortraitMeta,
                  enableDynamicMedia: enableDynamicCharacterAvatar,
                  useDefaultUserAvatarFallback: false,
                  fallbackText: _effectiveSpeakerName,
                  accentColor: _effectiveSpeakerAccent,
                  radius: 24,
                  borderWidth: 2.0,
                ),
              ),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                child: Column(
              crossAxisAlignment:
                  isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (!isUser)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 5),
                    child: Text(
                      _effectiveSpeakerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isDesktopTavernLayout(context) ? 14.2 : 12.8,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                        color: tokens.isDark
                            ? Colors.white.withOpacityCompat(0.94)
                            : tokens.primaryText,
                        shadows: tokens.isDark
                            ? const [
                                Shadow(
                                  blurRadius: 6,
                                  color: Color(0xBB000000),
                                  offset: Offset(0, 1),
                                ),
                              ]
                            : [
                                Shadow(
                                  blurRadius: 6,
                                  color: tokens.scaffoldBg.withOpacityCompat(0.95),
                                ),
                              ],
                      ),
                    ),
                  ),
                Builder(
                  builder: (ctx) {
                    final sideStyle = isUser
                        ? prefs.bubbleStyle.userBubble
                        : prefs.bubbleStyle.aiBubble;
                    final look = TavernStyledBubbleContainer.resolveTextLook(
                      style: sideStyle,
                      isUser: isUser,
                      accentColor: _effectiveSpeakerAccent,
                      tokens: tokens,
                    );
                    return TavernStyledBubbleContainer(
                      key: Key(
                        isUser
                            ? 'styled_user_bubble_${message.id}'
                            : 'styled_ai_bubble_${message.id}',
                      ),
                      style: sideStyle,
                      isUser: isUser,
                      accentColor: _effectiveSpeakerAccent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 11,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (message.isVoice)
                            _VoiceMessageBubbleBody(message: message)
                          else
                            _buildRichText(
                              text: message.content,
                              fontSize: prefs.proseStyle.fontSize,
                              lineHeight: prefs.lineHeight,
                              isStreaming: message.isStreaming,
                              isUserMessage: isUser,
                              globalFontPreset: prefs.fontPreset,
                              proseStyle: prefs.proseStyle,
                              dialogueStyle: prefs.dialogueStyle,
                              thoughtStyle: prefs.thoughtStyle,
                              bubbleTextColorOverride: look.textColorOverride,
                              bubbleTextShadows: look.textShadows,
                            ),
                          ClipRect(
                            child: AnimatedSize(
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.topLeft,
                              child: (!isUser &&
                                      message.statusData != null &&
                                      !message.isStreaming)
                                  ? StatusBarCard(
                                      key: ValueKey('status_bbl_${message.id}'),
                                      status: message.statusData!,
                                      accentColor: accentColor,
                                      blur: prefs.glassBlur,
                                      showAffinity: showAffinity,
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ),
                          if (!message.isStreaming &&
                              (message.illustrations.isNotEmpty ||
                                  isGeneratingIllustration ||
                                  (illustrationError != null &&
                                      illustrationError!.trim().isNotEmpty)))
                            MessageIllustrationsGallery(
                              illustrations: message.illustrations,
                              accentColor: accentColor,
                              isGenerating: isGeneratingIllustration,
                              stageText: illustrationStageText,
                              failedError: illustrationError,
                              onRetryDirect: onRetryIllustrationDirect ??
                                  onGenerateIllustration,
                              onEditPromptRetry:
                                  onEditPromptRetryIllustration ??
                                      onGenerateIllustration,
                              onDismissError: onDismissIllustrationError,
                              onRegenerateWithPrompt: onRegenerateIllustration,
                              onUseAsBackground: onUseIllustrationAsBackground,
                              onDeleteIllustration: onDeleteIllustration,
                            ),
                          if (!isUser && !message.isStreaming)
                            ..._buildPresetChoiceCards(),
                        ],
                      ),
                    );
                  },
                ),
                ClipRect(
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topLeft,
                    child: (!isUser && !message.isStreaming)
                        ? Padding(
                            padding: const EdgeInsets.only(top: 5, left: 4),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (!message.isVoice &&
                                    message.content.trim().isNotEmpty &&
                                    onPlayVoice != null)
                                  CharacterVoicePlayPill(
                                    key: Key('message_voice_play_${message.id}'),
                                    accentColor: accentColor,
                                    isLoading: isVoiceLoading,
                                    isPlaying: isVoicePlaying,
                                    emotionLabel: voiceEmotionLabel,
                                    onTap: onPlayVoice!,
                                    compact: true,
                                  ),
                                if (!message.isVoice &&
                                    message.content.trim().isNotEmpty &&
                                    onPeekInnerThought != null)
                                  _InnerThoughtQuickPill(
                                    key: Key('message_inner_thought_${message.id}'),
                                    accentColor: accentColor,
                                    onTap: onPeekInnerThought!,
                                    compact: true,
                                  ),
                                if (!message.isVoice &&
                                    message.content.trim().isNotEmpty &&
                                    onGenerateIllustration != null)
                                  _IllustrationQuickPill(
                                    key: Key(
                                      'message_illustration_pill_${message.id}',
                                    ),
                                    accentColor: accentColor,
                                    isGenerating: isGeneratingIllustration,
                                    hasError: illustrationError != null &&
                                        illustrationError!.trim().isNotEmpty,
                                    hasIllustrations:
                                        message.illustrations.isNotEmpty,
                                    onTap: (illustrationError != null &&
                                            illustrationError!.trim().isNotEmpty)
                                        ? (onRetryIllustrationDirect ??
                                            onGenerateIllustration!)
                                        : onGenerateIllustration!,
                                    compact: true,
                                  ),
                                if (message
                                        .pluginCleanReport?.shouldShowBadge ??
                                    false)
                                  _PluginCleanReportPill(
                                    key: Key(
                                      'message_plugin_clean_pill_${message.id}',
                                    ),
                                    report: message.pluginCleanReport!,
                                    accentColor: _effectiveSpeakerAccent,
                                    compact: true,
                                    onTap: () => showPluginCleanReportDialog(
                                      context,
                                      report: message.pluginCleanReport!,
                                      accentColor: _effectiveSpeakerAccent,
                                      onToggleDraft: onToggleCleanDraft,
                                    ),
                                  ),
                                if (message.worldbookHits.isNotEmpty)
                                  WorldbookHitsBadge(
                                    hits: message.worldbookHits,
                                    accentColor: _effectiveSpeakerAccent,
                                    onTap: () => showWorldbookHitsDialog(
                                      context,
                                      hits: message.worldbookHits,
                                      accentColor: _effectiveSpeakerAccent,
                                    ),
                                  ),
                                if (message.memoryHits.isNotEmpty)
                                  MemoryHitsBadge(
                                    hits: message.memoryHits,
                                    accentColor: _effectiveSpeakerAccent,
                                    onTap: () => showMemoryHitsDialog(
                                      context,
                                      hits: message.memoryHits,
                                      accentColor: _effectiveSpeakerAccent,
                                    ),
                                  ),
                                if (message.storyStateDiff.isNotEmpty)
                                  StoryStateDiffBadge(
                                    diffs: message.storyStateDiff,
                                    accentColor: _effectiveSpeakerAccent,
                                    onTap: onOpenStoryState,
                                  ),
                                if (isLatestAssistant && !isGenerating)
                                  _BranchIndicator(
                                    activeIndex: message.activeBranchIndex,
                                    total: message.branchCount,
                                    onPrev: () => onSwipeBranch(-1),
                                    onNextBranch: () => onSwipeBranch(1),
                                    onRegenerate: onRegenerate,
                                  ),
                              ],
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (isUser) ...[
          const SizedBox(width: 10),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: TavernUserAvatar(
              source: userAvatar,
              fallbackText: (userName?.trim().isNotEmpty ?? false)
                  ? userName!.trim()
                  : '旅',
              accentColor: tokens.accent,
              radius: 22,
              borderWidth: 1.8,
            ),
          ),
        ],
      ],
    );
      },
    );
  }

  void _showActionSheet(BuildContext context) {
    HapticFeedback.mediumImpact();
    final tokens = context.tavernTokens;

    showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 420,
      builder: (sheetCtx) {
        final maxSheetHeight = MediaQuery.sizeOf(sheetCtx).height * 0.78;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: GlassSurface(
              blur: prefs.glassBlur + 4,
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxSheetHeight),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: tokens.secondaryText.withOpacityCompat(0.35),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                  if (message.role == MessageRole.assistant &&
                      !message.isStreaming &&
                      !message.isVoice &&
                      !isGenerating &&
                      onContinueMessage != null)
                    _ActionTile(
                      key: const Key('action_continue_message'),
                      icon: Icons.edit_road_rounded,
                      label: '✍️ 续写这一段（保留原文，接续下文）',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onContinueMessage!();
                      },
                    ),
                  if (isLatestAssistant && !message.isStreaming && !isGenerating)
                    _ActionTile(
                      key: const Key('action_rewrite_message'),
                      icon: Icons.refresh_rounded,
                      label: '🔄 重写此条回复（重新生成新分支）',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onRegenerate();
                      },
                    ),
                  if (message.role == MessageRole.assistant &&
                      !message.isStreaming &&
                      !message.isVoice &&
                      onPlayVoice != null)
                    _ActionTile(
                      icon: isVoicePlaying
                          ? Icons.stop_circle_outlined
                          : Icons.record_voice_over_rounded,
                      label: isVoicePlaying ? '停止角色配音' : '情感配音演绎此条台词',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onPlayVoice!();
                      },
                    ),
                  if (message.role == MessageRole.assistant &&
                      !message.isStreaming &&
                      !message.isVoice &&
                      onPeekInnerThought != null)
                    _ActionTile(
                      icon: Icons.psychology_alt_rounded,
                      label: '🔮 偷看 TA 此刻的真实心声',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onPeekInnerThought!();
                      },
                    ),
                  if (!message.isStreaming &&
                      !message.isVoice &&
                      onCreatePolaroid != null)
                    _ActionTile(
                      icon: Icons.camera_alt_rounded,
                      label: '📸 定格此段为心动拍立得',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onCreatePolaroid!();
                      },
                    ),
                  if (!message.isStreaming &&
                      !message.isVoice &&
                      onCreateQuotePoster != null)
                    _ActionTile(
                      icon: Icons.auto_awesome_mosaic_rounded,
                      label: '🖼️ 生成名场面金句卡片（保存 PNG）',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onCreateQuotePoster!();
                      },
                    ),
                  if (!message.isStreaming &&
                      !message.isVoice &&
                      onGenerateIllustration != null)
                    _ActionTile(
                      icon: (illustrationError != null &&
                              illustrationError!.trim().isNotEmpty)
                          ? Icons.refresh_rounded
                          : Icons.brush_rounded,
                      label: (illustrationError != null &&
                              illustrationError!.trim().isNotEmpty)
                          ? '🎨 重试为此幕生成剧情插画（AI 写词 + 生图）'
                          : (message.illustrations.isNotEmpty
                              ? '🎨 为此幕再画一张剧情插画（AI 写词 + 生图）'
                              : '🎨 为此幕画剧情插画（AI 写词 + 生图）'),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onGenerateIllustration!();
                      },
                    ),
                  if (!message.isVoice)
                    _ActionTile(
                      icon: Icons.copy_rounded,
                      label: '复制内容',
                      onTap: () {
                        final visibleText = _resolveVisibleContent();
                        Clipboard.setData(ClipboardData(text: visibleText));
                        Navigator.pop(sheetCtx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('已复制到剪贴板'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      },
                    ),
                  if (!message.isVoice && !message.isStreaming && !isGenerating)
                    _ActionTile(
                      icon: Icons.edit_outlined,
                      label: '编辑消息',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        _showEditDialog(context);
                      },
                    ),
                  if (onForkWorldline != null &&
                      !message.isStreaming &&
                      !isGenerating)
                    _ActionTile(
                      icon: Icons.call_split_rounded,
                      label: '从此楼层分叉平行世界线',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onForkWorldline!();
                      },
                    ),
                  if (!message.isStreaming && !isGenerating)
                    _ActionTile(
                      icon: Icons.delete_outline_rounded,
                      label: '删除此消息',
                      isDanger: true,
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onDelete();
                      },
                    ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showEditDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => _EditMessageDialog(
        initialText: message.content,
        onSave: onEdit,
      ),
    );
  }
}

class _EditMessageDialog extends StatefulWidget {
  const _EditMessageDialog({
    required this.initialText,
    required this.onSave,
  });

  final String initialText;
  final ValueChanged<String> onSave;

  @override
  State<_EditMessageDialog> createState() => _EditMessageDialogState();
}

class _EditMessageDialogState extends State<_EditMessageDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      title: const Text('编辑消息'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.accent.withOpacityCompat(0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: tokens.accent.withOpacityCompat(0.28),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: tokens.accent,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    '保存编辑后，服务端将自动重置并重新计算本会话的已合并/归档记忆，确保后续剧情与修改后的内容保持一致。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
              ],
            ),
          ),
          TextField(
            controller: _controller,
            maxLines: 7,
            minLines: 3,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            widget.onSave(_controller.text);
            Navigator.pop(context);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 语音气泡内容组件（带播放/停止控制与动态声波条）
class _VoiceMessageBubbleBody extends StatefulWidget {
  const _VoiceMessageBubbleBody({required this.message});

  final ChatMessage message;

  @override
  State<_VoiceMessageBubbleBody> createState() =>
      _VoiceMessageBubbleBodyState();
}

class _VoiceMessageBubbleBodyState extends State<_VoiceMessageBubbleBody>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animCtrl;

  bool get _isPlaying =>
      VoiceService.instance.activePlayingId == widget.message.id;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
    );
  }

  @override
  void dispose() {
    _animCtrl.dispose();
    super.dispose();
  }

  void _onPlayStateChanged() {
    if (!mounted) return;
    if (_isPlaying) {
      _animCtrl.repeat(reverse: true);
    } else {
      _animCtrl.stop();
      _animCtrl.value = 0;
    }
    setState(() {});
  }

  Future<void> _togglePlay() async {
    HapticFeedback.selectionClick();
    if (_isPlaying) {
      await VoiceService.instance.stopPlaying(
        onStateChanged: _onPlayStateChanged,
      );
    } else {
      await VoiceService.instance.playVoice(
        messageId: widget.message.id,
        filePath: widget.message.voiceFilePath,
        durationSec: widget.message.voiceDurationSec ?? 3,
        onStateChanged: _onPlayStateChanged,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final sec = widget.message.voiceDurationSec ?? 3;
    final barCount = (6 + sec * 0.7).round().clamp(7, 16);
    const heights = [0.42, 0.75, 0.55, 0.95, 0.62, 0.85, 0.48, 0.90];

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _togglePlay,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withOpacityCompat(0.24),
            ),
            alignment: Alignment.center,
            child: Icon(
              _isPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded,
              size: 18,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 9),
          AnimatedBuilder(
            animation: _animCtrl,
            builder: (_, __) {
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(barCount, (index) {
                  final base = heights[index % heights.length];
                  final wave = _isPlaying
                      ? (0.35 +
                          0.65 *
                              ((base + _animCtrl.value * (index.isEven ? 0.5 : -0.4))
                                  .clamp(0.25, 1.0)))
                      : base;
                  return Container(
                    width: 2.8,
                    height: 18 * wave,
                    margin: const EdgeInsets.symmetric(horizontal: 1.4),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacityCompat(0.92),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  );
                }),
              );
            },
          ),
          const SizedBox(width: 9),
          Text(
            '$sec"',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _SafeBranchSwipeDetector extends StatefulWidget {
  const _SafeBranchSwipeDetector({
    required this.canSwipeNext,
    required this.canSwipePrev,
    required this.onSwipeBranch,
    required this.onLongPress,
    required this.onSecondaryTapUp,
    required this.child,
  });

  final bool canSwipeNext;
  final bool canSwipePrev;
  final ValueChanged<int> onSwipeBranch;
  final VoidCallback onLongPress;
  final GestureTapUpCallback onSecondaryTapUp;
  final Widget child;

  @override
  State<_SafeBranchSwipeDetector> createState() =>
      _SafeBranchSwipeDetectorState();
}

class _SafeBranchSwipeDetectorState extends State<_SafeBranchSwipeDetector> {
  double _accumDx = 0;
  double _accumDy = 0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onHorizontalDragStart: (_) {
        _accumDx = 0;
        _accumDy = 0;
      },
      onHorizontalDragUpdate: (details) {
        _accumDx += details.delta.dx;
        _accumDy += details.delta.dy.abs();
      },
      onHorizontalDragCancel: () {
        _accumDx = 0;
        _accumDy = 0;
      },
      onHorizontalDragEnd: (details) {
        final dx = _accumDx;
        final dy = _accumDy;
        _accumDx = 0;
        _accumDy = 0;
        final vx = details.primaryVelocity ?? 0;
        // 要求明确的水平位移与速度，彻底过滤上下滚动时的轻微斜滑误触
        if (dx.abs() < 68 || dx.abs() <= dy * 1.8 || vx.abs() < 320) return;
        if (vx < 0 && dx < 0 && widget.canSwipeNext) {
          HapticFeedback.selectionClick();
          widget.onSwipeBranch(1);
        } else if (vx > 0 && dx > 0 && widget.canSwipePrev) {
          HapticFeedback.selectionClick();
          widget.onSwipeBranch(-1);
        }
      },
      onLongPress: widget.onLongPress,
      onSecondaryTapUp: widget.onSecondaryTapUp,
      child: widget.child,
    );
  }
}

class _BranchIndicator extends StatefulWidget {
  const _BranchIndicator({
    required this.activeIndex,
    required this.total,
    required this.onPrev,
    required this.onNextBranch,
    required this.onRegenerate,
  });

  final int activeIndex;
  final int total;
  final VoidCallback onPrev;
  final VoidCallback onNextBranch;
  final VoidCallback onRegenerate;

  @override
  State<_BranchIndicator> createState() => _BranchIndicatorState();
}

class _BranchIndicatorState extends State<_BranchIndicator> {
  bool _confirmRegenArmed = false;
  Timer? _resetTimer;

  @override
  void didUpdateWidget(covariant _BranchIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndex != widget.activeIndex ||
        oldWidget.total != widget.total) {
      _disarm(notify: false);
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  void _disarm({bool notify = true}) {
    _resetTimer?.cancel();
    _resetTimer = null;
    if (_confirmRegenArmed) {
      if (notify && mounted) {
        setState(() => _confirmRegenArmed = false);
      } else {
        _confirmRegenArmed = false;
      }
    }
  }

  void _handleRegenerateTap() {
    if (!_confirmRegenArmed) {
      HapticFeedback.selectionClick();
      setState(() => _confirmRegenArmed = true);
      _resetTimer?.cancel();
      _resetTimer = Timer(const Duration(seconds: 3), () {
        _resetTimer = null;
        if (mounted && _confirmRegenArmed) {
          setState(() => _confirmRegenArmed = false);
        }
      });
      return;
    }
    _disarm(notify: true);
    HapticFeedback.lightImpact();
    widget.onRegenerate();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final hasNextExisting = widget.activeIndex < widget.total - 1;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: widget.activeIndex > 0 ? widget.onPrev : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Icon(
              Icons.chevron_left_rounded,
              size: 18,
              color: widget.activeIndex > 0
                  ? tokens.secondaryText
                  : tokens.secondaryText.withOpacityCompat(0.28),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '${widget.activeIndex + 1} / ${widget.total}',
            style: TextStyle(
              fontSize: 11,
              color: tokens.secondaryText,
            ),
          ),
        ),
        if (hasNextExisting)
          GestureDetector(
            onTap: widget.onNextBranch,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: tokens.secondaryText,
              ),
            ),
          )
        else
          Tooltip(
            message: _confirmRegenArmed ? '再次点击立即重新生成新分支' : '生成新分支（需二次点击防误触）',
            child: GestureDetector(
              key: const Key('branch_regenerate_btn'),
              onTap: _handleRegenerateTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                margin: const EdgeInsets.only(left: 2),
                padding: EdgeInsets.symmetric(
                  horizontal: _confirmRegenArmed ? 7 : 3,
                  vertical: 2,
                ),
                decoration: _confirmRegenArmed
                    ? BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.18),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: tokens.accent.withOpacityCompat(0.55),
                          width: 0.9,
                        ),
                      )
                    : null,
                child: _confirmRegenArmed
                    ? Text(
                        '确认重生成',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.accent,
                        ),
                      )
                    : Icon(
                        Icons.add_rounded,
                        size: 16,
                        color: tokens.secondaryText,
                      ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.isDanger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isDanger;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final color = isDanger ? Colors.redAccent : tokens.primaryText;
    return ListTile(
      leading: Icon(icon, color: color, size: 20),
      title: Text(
        label,
        style: TextStyle(color: color, fontSize: 14.5),
      ),
      dense: true,
      onTap: onTap,
    );
  }
}

/// AI 回复下方微型「🔮 心声」偷看潜台词胶囊按钮
class _InnerThoughtQuickPill extends StatelessWidget {
  const _InnerThoughtQuickPill({
    super.key,
    required this.accentColor,
    required this.onTap,
    this.compact = false,
  });

  final Color accentColor;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Tooltip(
      message: '偷看 TA 此刻表面台词背后的真实心声',
      child: Material(
        color: accentColor.withValues(alpha: tokens.isDark ? 0.16 : 0.10),
        shape: StadiumBorder(
          side: BorderSide(
            color: accentColor.withValues(alpha: tokens.isDark ? 0.42 : 0.34),
            width: 0.9,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 9,
              vertical: compact ? 3.5 : 4.5,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.psychology_alt_rounded,
                  size: compact ? 13 : 14,
                  color: accentColor,
                ),
                const SizedBox(width: 4),
                Text(
                  '心声',
                  style: TextStyle(
                    fontSize: compact ? 11 : 11.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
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

/// AI 回复下方微型「🎨 配图 / 重试配图 / 再画一张」一键生图胶囊按钮
class _IllustrationQuickPill extends StatelessWidget {
  const _IllustrationQuickPill({
    super.key,
    required this.accentColor,
    required this.isGenerating,
    required this.hasError,
    required this.hasIllustrations,
    required this.onTap,
    this.compact = false,
  });

  final Color accentColor;
  final bool isGenerating;
  final bool hasError;
  final bool hasIllustrations;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final warnTone =
        tokens.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);
    final tone = hasError ? warnTone : accentColor;
    final label = isGenerating
        ? '绘图中…'
        : (hasError ? '重试配图' : (hasIllustrations ? '再画一张' : '配图'));
    final tooltip = isGenerating
        ? '正在为这一幕绘制剧情插画，请稍候'
        : (hasError
            ? '上次生图未能完成，点击立即重新为本幕生图'
            : (hasIllustrations
                ? '为这一幕再绘制一张新的剧情插画'
                : '为这一幕生成剧情插画（AI 写词 + 生图）'));

    return Tooltip(
      message: tooltip,
      child: Material(
        color: tone.withValues(
          alpha: hasError
              ? (tokens.isDark ? 0.22 : 0.14)
              : (tokens.isDark ? 0.16 : 0.10),
        ),
        shape: StadiumBorder(
          side: BorderSide(
            color: tone.withValues(
              alpha: hasError ? 0.62 : (tokens.isDark ? 0.42 : 0.34),
            ),
            width: 0.9,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: isGenerating ? null : onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 9,
              vertical: compact ? 3.5 : 4.5,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isGenerating)
                  SizedBox(
                    width: compact ? 11 : 12,
                    height: compact ? 11 : 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: tone,
                    ),
                  )
                else
                  Icon(
                    hasError
                        ? Icons.refresh_rounded
                        : (hasIllustrations
                            ? Icons.add_photo_alternate_outlined
                            : Icons.brush_rounded),
                    size: compact ? 13 : 14,
                    color: tone,
                  ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: compact ? 11 : 11.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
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

/// Ny八股去除器等第三方文风净化插件在 AI 回复下方展示的独立提示与底稿切换胶囊
class _PluginCleanReportPill extends StatelessWidget {
  const _PluginCleanReportPill({
    super.key,
    required this.report,
    required this.accentColor,
    required this.onTap,
    this.compact = false,
  });

  final PluginCleanReport report;
  final Color accentColor;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final Color tone;
    final IconData icon;
    final String label;
    final String tooltip;

    if (report.isReviewPending) {
      tone = tokens.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);
      icon = Icons.find_replace_rounded;
      label = '去八股待审 ${report.totalHits} 处';
      tooltip = '${report.pluginName} 检测到 ${report.totalHits} 处八股描写，点击预览或一键替换';
    } else if (report.restored) {
      tone = tokens.secondaryText;
      icon = Icons.history_rounded;
      label = '已还原原稿 (${report.totalHits})';
      tooltip = '已恢复 ${report.pluginName} 净化前原稿，点击查看明细或重新应用去八股';
    } else {
      tone = tokens.isDark ? const Color(0xFF34D399) : const Color(0xFF059669);
      icon = Icons.auto_fix_high_rounded;
      label = '已去八股 ${report.totalHits} 处';
      tooltip = '${report.pluginName} 已净化本条回复 ${report.totalHits} 处，点击查看修改明细或一键恢复原稿';
    }

    return Tooltip(
      message: tooltip,
      child: Material(
        color: tone.withValues(alpha: tokens.isDark ? 0.16 : 0.11),
        shape: StadiumBorder(
          side: BorderSide(
            color: tone.withValues(alpha: tokens.isDark ? 0.48 : 0.36),
            width: 0.9,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 9,
              vertical: compact ? 3.5 : 4.5,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: compact ? 13 : 14, color: tone),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: compact ? 11 : 11.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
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

/// 展示 Ny八股去除器在本条消息上的全部修改明细，并支持一键恢复原稿 / 重新应用去八股
Future<void> showPluginCleanReportDialog(
  BuildContext context, {
  required PluginCleanReport report,
  required Color accentColor,
  Future<bool> Function(bool restore)? onToggleDraft,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogCtx) => _PluginCleanReportDialog(
      initialReport: report,
      accentColor: accentColor,
      onToggleDraft: onToggleDraft,
    ),
  );
}

class _PluginCleanReportDialog extends StatefulWidget {
  const _PluginCleanReportDialog({
    required this.initialReport,
    required this.accentColor,
    this.onToggleDraft,
  });

  final PluginCleanReport initialReport;
  final Color accentColor;
  final Future<bool> Function(bool restore)? onToggleDraft;

  @override
  State<_PluginCleanReportDialog> createState() =>
      _PluginCleanReportDialogState();
}

class _PluginCleanReportDialogState extends State<_PluginCleanReportDialog> {
  late bool _restored;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _restored = widget.initialReport.restored;
  }

  Future<void> _handleToggle() async {
    final cb = widget.onToggleDraft;
    if (cb == null || _submitting) return;
    final nextRestore = !_restored;
    setState(() => _submitting = true);
    try {
      final ok = await cb(nextRestore);
      if (!mounted) return;
      if (ok) {
        setState(() => _restored = nextRestore);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              nextRestore ? '已恢复本条消息去八股前的原稿' : '已应用去八股净化版本',
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('切换底稿失败，请稍后重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final report = widget.initialReport;
    final emerald =
        tokens.isDark ? const Color(0xFF34D399) : const Color(0xFF059669);
    final danger =
        tokens.isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
    final amber =
        tokens.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);

    final statusLabel = (report.mode == 'review' && _restored)
        ? '待审阅预览'
        : (_restored ? '当前显示原稿' : '已自动去味');
    final statusColor = (report.mode == 'review' && _restored)
        ? amber
        : (_restored ? tokens.secondaryText : emerald);

    return Dialog(
      backgroundColor: tokens.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: tokens.glassBorder),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 620),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: emerald.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.auto_fix_high_rounded,
                      size: 18,
                      color: emerald,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          report.pluginName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '共 ${report.totalHits} 处 | 老套词汇 ${report.regexHits} 处 | 啰嗦句式 ${report.syntaxHits} 处',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: statusColor.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: report.hits.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            '已完成本条消息去八股净化',
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: report.hits.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final hit = report.hits[idx];
                          final tagColor =
                              hit.isSyntax ? widget.accentColor : emerald;
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.scaffoldBg.withValues(alpha: 0.58),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: tokens.glassBorder.withValues(alpha: 0.7),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tagColor.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        hit.isSyntax ? '句式' : '词汇',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: tagColor,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        hit.ruleName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: danger.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                      child: Text(
                                        hit.before,
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          color: danger,
                                          decoration:
                                              TextDecoration.lineThrough,
                                        ),
                                      ),
                                    ),
                                    Icon(
                                      Icons.arrow_forward_rounded,
                                      size: 14,
                                      color: tokens.secondaryText,
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: emerald.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(7),
                                      ),
                                      child: Text(
                                        hit.after.isEmpty
                                            ? '[已删去]'
                                            : hit.after,
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          fontWeight: FontWeight.w700,
                                          color: emerald,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (report.hasDraft && widget.onToggleDraft != null) ...[
                    FilledButton.icon(
                      key: const Key('plugin_clean_toggle_draft_btn'),
                      onPressed: _submitting ? null : _handleToggle,
                      style: FilledButton.styleFrom(
                        backgroundColor: _restored ? emerald : widget.accentColor,
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: _submitting
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Icon(
                              _restored
                                  ? Icons.auto_fix_high_rounded
                                  : Icons.restore_rounded,
                              size: 16,
                            ),
                      label: Text(_restored ? '一键应用去八股' : '一键恢复原稿'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
