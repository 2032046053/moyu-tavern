import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../../characters/domain/character.dart';
import '../../../image_gen/presentation/image_gen_studio_widgets.dart';
import '../../../play_modes/domain/play_mode_models.dart';
import '../../../play_modes/presentation/inner_thought_and_diary_sheets.dart';
import '../../domain/chat_message.dart';
import '../chat_controller.dart';
import 'preset_choice_card.dart';
import 'rich_rp_text.dart';
import 'stage_micro_fx.dart';

/// Galgame 视觉小说剧场模式主舞台：
/// 上半区 100% 留白清晰欣赏动态/静态背景立绘；
/// 下半区悬浮 3 枚风格化剧情分支选项胶囊 + 经典日式琉璃角色铭牌台词框（支持念台词、偷看心声、分支切换与历史 Log 回看）。
class GalgameTheaterStage extends StatefulWidget {
  const GalgameTheaterStage({
    super.key,
    required this.character,
    required this.messages,
    required this.isGenerating,
    required this.onSelectChoice,
    this.streamingPatchListenable,
    this.onSpeakLatest,
    this.onSwitchBranch,
    this.onRegenerate,
    this.onCreatePolaroid,
    this.onCreateQuotePoster,
    this.onGenerateIllustration,
    this.isGeneratingIllustration = false,
    this.illustrationStageText = '',
    this.illustrationError,
    this.onRetryIllustrationDirect,
    this.onEditPromptRetryIllustration,
    this.onDismissIllustrationError,
    this.onContinueLatest,
  });

  final CharacterCardModel character;
  final List<ChatMessage> messages;
  final bool isGenerating;
  final ValueChanged<String> onSelectChoice;
  final ValueListenable<StreamingMessagePatch?>? streamingPatchListenable;
  final ValueChanged<ChatMessage>? onSpeakLatest;
  final void Function(ChatMessage message, int delta)? onSwitchBranch;
  final VoidCallback? onRegenerate;
  final ValueChanged<ChatMessage>? onCreatePolaroid;
  final ValueChanged<ChatMessage>? onCreateQuotePoster;
  final ValueChanged<ChatMessage>? onGenerateIllustration;
  final bool isGeneratingIllustration;
  final String illustrationStageText;
  final String? illustrationError;
  final ValueChanged<ChatMessage>? onRetryIllustrationDirect;
  final ValueChanged<ChatMessage>? onEditPromptRetryIllustration;
  final ValueChanged<ChatMessage>? onDismissIllustrationError;
  final ValueChanged<ChatMessage>? onContinueLatest;

  @override
  State<GalgameTheaterStage> createState() => _GalgameTheaterStageState();
}

class _GalgameTheaterStageState extends State<GalgameTheaterStage> {
  List<GalgameChoiceOption> _choices = const <GalgameChoiceOption>[];
  String _presetChoiceTitle = '';
  bool _loadingChoices = false;
  bool _choicesExpanded = true;
  String _lastSeedMessageId = '';
  String _lastPresetChoiceSig = '';
  int _choiceRequestEpoch = 0;

  ChatMessage? get _latestAssistant {
    for (var i = widget.messages.length - 1; i >= 0; i--) {
      if (widget.messages[i].role == MessageRole.assistant) {
        return widget.messages[i];
      }
    }
    return null;
  }

  bool _syncChoicesFromLatestPresetMessage() {
    final latest = _latestAssistant;
    if (latest == null || latest.isStreaming) return false;
    final parsed =
        PresetChoiceParser.extract(latest.content, isStreaming: false);
    if (parsed.blocks.isEmpty) return false;
    final block = parsed.blocks.last;
    if (block.items.isEmpty) return false;
    final sig = '${latest.id}:${block.title}:${block.items.length}';
    if (sig == _lastPresetChoiceSig) return true;
    _lastPresetChoiceSig = sig;
    _presetChoiceTitle = block.title;
    const tones = ['warm', 'bold', 'playful'];
    const fallbackEmojis = ['✨', '🚀', '💬', '😈', '🔮', '🌙'];
    _choices = [
      for (var i = 0; i < block.items.length; i++)
        GalgameChoiceOption(
          style: block.items[i].label.isNotEmpty
              ? block.items[i].label
              : '选项 ${i + 1}',
          emoji: block.items[i].emoji.isNotEmpty
              ? block.items[i].emoji
              : fallbackEmojis[i % fallbackEmojis.length],
          tone: tones[i % tones.length],
          label: block.items[i].text,
          content: block.items[i].text,
        ),
    ];
    _choicesExpanded = true;
    return true;
  }

  @override
  void initState() {
    super.initState();
    if (!_syncChoicesFromLatestPresetMessage()) {
      _seedFallbackChoices();
    }
  }

  @override
  void didUpdateWidget(covariant GalgameTheaterStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.character.id != widget.character.id) {
      _choiceRequestEpoch++;
      _loadingChoices = false;
      _lastSeedMessageId = '';
      _lastPresetChoiceSig = '';
      _presetChoiceTitle = '';
      if (!_syncChoicesFromLatestPresetMessage()) {
        _seedFallbackChoices();
      }
      return;
    }
    final latest = _latestAssistant;
    if (latest != null && !widget.isGenerating && !latest.isStreaming) {
      if (_syncChoicesFromLatestPresetMessage()) {
        _lastSeedMessageId = latest.id;
        return;
      }
      if (latest.id != _lastSeedMessageId) {
        _lastSeedMessageId = latest.id;
        _presetChoiceTitle = '';
        _lastPresetChoiceSig = '';
        if (_choices.isEmpty) {
          _seedFallbackChoices();
        }
      }
    }
  }

  void _seedFallbackChoices() {
    final name = widget.character.name;
    _choices = [
      GalgameChoiceOption(
        style: '温柔共情',
        emoji: '🌸',
        tone: 'warm',
        label: '轻声回应，顺势拉近距离',
        content: '*轻轻向前走近半步，语气温柔地看着$name* 「别想太多，有我在你身边呢。」',
      ),
      GalgameChoiceOption(
        style: '主动推进',
        emoji: '⚡',
        tone: 'bold',
        label: '直球追问，推动主线发展',
        content: '*直视着$name的眼睛，微微扬眉* 「既然说到这里了，不如把你真正想说的事告诉我？」',
      ),
      GalgameChoiceOption(
        style: '反差整活',
        emoji: '✨',
        tone: 'playful',
        label: '故意打趣，逗出反差反应',
        content: '*故意拖长尾音笑了笑，顺手递过一杯热饮* 「怎么感觉某人嘴上很镇定，耳朵却悄悄红了？」',
      ),
    ];
  }

  Future<void> _refreshChoices() async {
    if (_loadingChoices || widget.isGenerating) return;
    HapticFeedback.selectionClick();
    final epoch = ++_choiceRequestEpoch;
    final charId = widget.character.id;
    final charName = widget.character.name;
    setState(() => _loadingChoices = true);
    try {
      final latestText =
          _latestAssistant?.content ?? widget.character.openingMessage;
      final list = await PlayModesApiService.instance.fetchGalgameChoices(
        characterId: charId,
        characterName: charName,
        latestAssistantText: latestText,
      );
      if (!mounted || epoch != _choiceRequestEpoch) return;
      setState(() {
        _choices = list;
        _choicesExpanded = true;
      });
    } catch (_) {
      // 保留当前兜底选项，不锁死加载态
    } finally {
      if (mounted && epoch == _choiceRequestEpoch) {
        setState(() => _loadingChoices = false);
      }
    }
  }

  void _openHistoryLogSheet(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final accent = widget.character.accentColor;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 640,
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
            ),
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.96),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: accent.withValues(alpha: 0.35)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
                    child: Row(
                      children: [
                        Icon(Icons.history_edu_rounded, color: accent, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '📜 视觉小说 · 剧情对话 Log (${widget.messages.length} 条)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: tokens.glassBorder),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(16),
                      itemCount: widget.messages.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, idx) {
                        final msg = widget.messages[idx];
                        final isUser = msg.role == MessageRole.user;
                        final speaker = isUser
                            ? '你'
                            : (msg.speakerName?.trim().isNotEmpty == true
                                ? msg.speakerName!
                                : widget.character.name);
                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: tokens.surfaceGlass.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isUser
                                  ? tokens.glassBorder
                                  : accent.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                speaker,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w800,
                                  color: isUser ? tokens.accent : accent,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                PresetChoiceParser.stripChoiceBlocks(msg.content),
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.6,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final accent = widget.character.accentColor;
    final latest = _latestAssistant;
    final displayText = latest?.content.trim().isNotEmpty == true
        ? latest!.content.trim()
        : widget.character.openingMessage.trim();
    final speaker = (latest?.speakerName?.trim().isNotEmpty == true)
        ? latest!.speakerName!
        : widget.character.name;
    final isNarrow = MediaQuery.sizeOf(context).width < 540;

    return Padding(
      key: const Key('galgame_theater_stage'),
      padding: EdgeInsets.fromLTRB(isNarrow ? 10 : 20, 6, isNarrow ? 10 : 20, 10),
      child: Column(
        children: [
          // 上半区域留白透明零遮挡观赏立绘，同时轻点可触发「摸摸头 / 捏捏脸 / 戳戳肩」互动彩蛋！
          Expanded(
            child: PortraitPokeOverlay(
              characterName: speaker,
              accentColor: accent,
              child: const SizedBox.expand(),
            ),
          ),

          // 分支选项胶囊区
          if (!widget.isGenerating && _choices.isNotEmpty) ...[
            Row(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () =>
                      setState(() => _choicesExpanded = !_choicesExpanded),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.52),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _choicesExpanded
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.keyboard_arrow_up_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 3),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 180),
                          child: Text(
                            _presetChoiceTitle.isNotEmpty
                                ? _presetChoiceTitle
                                : '剧情分支选项',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  key: const Key('galgame_refresh_choices_btn'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: _loadingChoices ? null : _refreshChoices,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: accent.withValues(alpha: 0.6)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_loadingChoices)
                          const SizedBox(
                            width: 11,
                            height: 11,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: Colors.white,
                            ),
                          )
                        else
                          const Icon(
                            Icons.auto_awesome_rounded,
                            size: 13,
                            color: Colors.white,
                          ),
                        const SizedBox(width: 4),
                        Text(
                          _loadingChoices ? '编剧构思中…' : 'AI 定制 3 个分支',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (_choicesExpanded) ...[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  children: [
                    for (var i = 0; i < _choices.length; i++) ...[
                      _GalgameChoicePill(
                        key: Key('galgame_choice_btn_$i'),
                        option: _choices[i],
                        onTap: () {
                          HapticFeedback.selectionClick();
                          widget.onSelectChoice(_choices[i].content);
                        },
                      ),
                      if (i != _choices.length - 1) const SizedBox(height: 6),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 22),
          ],

          // 底部经典日式 Galgame 琉璃角色台词框
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                    child: Container(
                      width: double.infinity,
                      constraints: BoxConstraints(
                        minHeight: 118,
                        maxHeight: isNarrow ? 214 : 240,
                      ),
                      padding: const EdgeInsets.fromLTRB(18, 22, 16, 10),
                      decoration: BoxDecoration(
                        color: tokens.isDark
                            ? const Color(0xFF0E1324).withValues(alpha: 0.80)
                            : Colors.white.withValues(alpha: 0.86),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.55),
                          width: 1.3,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: accent.withValues(alpha: 0.18),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Flexible(
                            child: SingleChildScrollView(
                              child: _buildDialogueBody(
                                tokens: tokens,
                                accent: accent,
                                speaker: speaker,
                                latest: latest,
                                fallbackText: displayText,
                                isNarrow: isNarrow,
                              ),
                            ),
                          ),
                          if (latest != null &&
                              !latest.isStreaming &&
                              (widget.isGeneratingIllustration ||
                                  (widget.illustrationError != null &&
                                      widget.illustrationError!
                                          .trim()
                                          .isNotEmpty))) ...[
                            const SizedBox(height: 6),
                            _buildIllustrationStatusStrip(
                              tokens: tokens,
                              accent: accent,
                              latest: latest,
                            ),
                          ],
                          const SizedBox(height: 8),
                          // 底部单行横向滑动工具条（永不折行挤压台词阅读区，窄屏优雅渐隐提示右滑）
                          SizedBox(
                            key: const Key('galgame_mini_actions_bar'),
                            height: 28,
                            child: ShaderMask(
                              shaderCallback: (bounds) => const LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                stops: [0.0, 0.90, 1.0],
                                colors: [
                                  Colors.white,
                                  Colors.white,
                                  Colors.transparent,
                                ],
                              ).createShader(bounds),
                              blendMode: BlendMode.dstIn,
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                physics: const BouncingScrollPhysics(),
                                padding: const EdgeInsets.only(right: 16),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (latest != null &&
                                        widget.onSpeakLatest != null) ...[
                                      _GalgameMiniAction(
                                        icon: Icons.volume_up_rounded,
                                        label: '念台词',
                                        accent: accent,
                                        onTap: () => widget.onSpeakLatest!(latest),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    if (latest != null) ...[
                                      _GalgameMiniAction(
                                        icon: Icons.psychology_alt_rounded,
                                        label: '心声',
                                        accent: accent,
                                        onTap: () => showInnerThoughtSheet(
                                          context,
                                          characterId: widget.character.id,
                                          characterName: speaker,
                                          accentColor: accent,
                                          portraitUrl:
                                              widget.character.portraitAssetOrUrl,
                                          messageContent: latest.content,
                                          source: 'tavern',
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    if (latest != null &&
                                        latest.illustrations.isNotEmpty) ...[
                                      _GalgameMiniAction(
                                        icon: Icons.photo_library_rounded,
                                        label: 'CG(${latest.illustrations.length})',
                                        accent: accent,
                                        onTap: () => showIllustrationLightbox(
                                          context,
                                          item: latest.illustrations.last,
                                          accentColor: accent,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    if (latest != null &&
                                        widget.onGenerateIllustration != null) ...[
                                      Builder(
                                        builder: (_) {
                                          final hasErr =
                                              widget.illustrationError != null &&
                                                  widget.illustrationError!
                                                      .trim()
                                                      .isNotEmpty;
                                          final warnTone = tokens.isDark
                                              ? const Color(0xFFFBBF24)
                                              : const Color(0xFFD97706);
                                          return _GalgameMiniAction(
                                            key: const Key(
                                              'galgame_illustration_action_btn',
                                            ),
                                            icon: widget.isGeneratingIllustration
                                                ? Icons.hourglass_top_rounded
                                                : (hasErr
                                                    ? Icons.refresh_rounded
                                                    : Icons.brush_rounded),
                                            label: widget.isGeneratingIllustration
                                                ? '绘图中…'
                                                : (hasErr
                                                    ? '重试配图'
                                                    : (latest.illustrations
                                                            .isNotEmpty
                                                        ? '再画一张'
                                                        : '插画')),
                                            accent: hasErr ? warnTone : accent,
                                            onTap: widget
                                                    .isGeneratingIllustration
                                                ? () {}
                                                : () {
                                                    if (hasErr &&
                                                        widget.onRetryIllustrationDirect !=
                                                            null) {
                                                      widget.onRetryIllustrationDirect!(
                                                        latest,
                                                      );
                                                    } else {
                                                      widget.onGenerateIllustration!(
                                                        latest,
                                                      );
                                                    }
                                                  },
                                          );
                                        },
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    if (latest != null &&
                                        widget.onCreatePolaroid != null) ...[
                                      _GalgameMiniAction(
                                        icon: Icons.photo_camera_rounded,
                                        label: '拍立得',
                                        accent: accent,
                                        onTap: () =>
                                            widget.onCreatePolaroid!(latest),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    if (latest != null &&
                                        widget.onCreateQuotePoster != null) ...[
                                      _GalgameMiniAction(
                                        icon: Icons.auto_awesome_mosaic_rounded,
                                        label: '金句卡',
                                        accent: accent,
                                        onTap: () =>
                                            widget.onCreateQuotePoster!(latest),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    _GalgameMiniAction(
                                      icon: Icons.history_edu_rounded,
                                      label: 'Log',
                                      accent: accent,
                                      onTap: () => _openHistoryLogSheet(context),
                                    ),
                                    if (latest != null &&
                                        latest.branches.length > 1 &&
                                        widget.onSwitchBranch != null) ...[
                                      const SizedBox(width: 6),
                                      _GalgameMiniAction(
                                        icon: Icons.swap_horiz_rounded,
                                        label:
                                            '${latest.activeBranchIndex + 1}/${latest.branches.length}',
                                        accent: accent,
                                        onTap: () =>
                                            widget.onSwitchBranch!(latest, 1),
                                      ),
                                    ],
                                    if (latest != null &&
                                        widget.onContinueLatest != null &&
                                        !widget.isGenerating) ...[
                                      const SizedBox(width: 6),
                                      _GalgameMiniAction(
                                        icon: Icons.edit_road_rounded,
                                        label: '续写',
                                        accent: accent,
                                        onTap: () =>
                                            widget.onContinueLatest!(latest),
                                      ),
                                    ],
                                    if (widget.onRegenerate != null &&
                                        !widget.isGenerating) ...[
                                      const SizedBox(width: 6),
                                      _GalgameMiniAction(
                                        icon: Icons.refresh_rounded,
                                        label: '重写',
                                        accent: accent,
                                        onTap: widget.onRegenerate!,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // 左上角悬浮角色铭牌（上方已留足 22px 间距，绝不遮挡分支选项胶囊）
                Positioned(
                  key: const Key('galgame_speaker_nameplate'),
                  top: -14,
                  left: 16,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [accent, tokens.secondaryAccent],
                      ),
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: 0.4),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Text(
                      '✦ $speaker',
                      style: const TextStyle(
                        fontSize: 12.6,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIllustrationStatusStrip({
    required TavernThemeTokens tokens,
    required Color accent,
    required ChatMessage latest,
  }) {
    final warnTone =
        tokens.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);
    if (widget.isGeneratingIllustration) {
      final stage = widget.illustrationStageText.trim();
      return Container(
        key: const Key('galgame_illustration_status_strip'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: tokens.isDark ? 0.16 : 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.8, color: accent),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                stage.isNotEmpty ? '🎨 $stage' : '🎨 正在根据剧情写词并绘制插画 CG…',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.4,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final cleanErr = (widget.illustrationError ?? '').trim();
    return Container(
      key: const Key('galgame_illustration_status_strip'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: warnTone.withValues(alpha: tokens.isDark ? 0.16 : 0.11),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: warnTone.withValues(alpha: 0.42)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 14, color: warnTone),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              '生图失败：$cleanErr',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.2,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
          ),
          if (widget.onRetryIllustrationDirect != null ||
              widget.onGenerateIllustration != null) ...[
            const SizedBox(width: 6),
            InkWell(
              key: const Key('galgame_illustration_retry_btn'),
              borderRadius: BorderRadius.circular(999),
              onTap: () => (widget.onRetryIllustrationDirect ??
                  widget.onGenerateIllustration)!(latest),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '重试',
                  style: TextStyle(
                    fontSize: 10.8,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ),
          ],
          if (widget.onEditPromptRetryIllustration != null) ...[
            const SizedBox(width: 5),
            InkWell(
              key: const Key('galgame_illustration_edit_retry_btn'),
              borderRadius: BorderRadius.circular(999),
              onTap: () => widget.onEditPromptRetryIllustration!(latest),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '改词',
                  style: TextStyle(
                    fontSize: 10.8,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ),
          ],
          if (widget.onDismissIllustrationError != null) ...[
            const SizedBox(width: 4),
            InkWell(
              key: const Key('galgame_illustration_dismiss_btn'),
              borderRadius: BorderRadius.circular(999),
              onTap: () => widget.onDismissIllustrationError!(latest),
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  Icons.close_rounded,
                  size: 13.5,
                  color: tokens.secondaryText,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDialogueBody({
    required TavernThemeTokens tokens,
    required Color accent,
    required String speaker,
    required ChatMessage? latest,
    required String fallbackText,
    required bool isNarrow,
  }) {
    Widget renderText(String raw, {required bool streaming}) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        if (streaming) {
          return Row(
            children: [
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: accent,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  '$speaker 正在酝酿下一段台词…',
                  style: TextStyle(
                    fontSize: 14,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
            ],
          );
        }
        return Text(
          '……（点击上方分支或直接在下方输入开启故事）',
          style: TextStyle(
            fontSize: isNarrow ? 14.5 : 15.6,
            height: 1.72,
            color: tokens.primaryText,
          ),
        );
      }
      return RichRpText(
        text: trimmed,
        fontSize: isNarrow ? 14.5 : 15.6,
        lineHeight: 1.72,
        isStreaming: streaming,
      );
    }

    final listenable = widget.streamingPatchListenable;
    if (widget.isGenerating && latest != null && listenable != null) {
      return ValueListenableBuilder<StreamingMessagePatch?>(
        valueListenable: listenable,
        builder: (_, patch, __) {
          final live = patch != null &&
                  patch.messageId == latest.id &&
                  patch.branchIndex == latest.activeBranchIndex
              ? patch.content
              : latest.content;
          return renderText(live, streaming: true);
        },
      );
    }

    if (widget.isGenerating) {
      return renderText(latest?.content ?? '', streaming: true);
    }
    return renderText(fallbackText, streaming: false);
  }
}

class _GalgameChoicePill extends StatelessWidget {
  const _GalgameChoicePill({
    super.key,
    required this.option,
    required this.onTap,
  });

  final GalgameChoiceOption option;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final toneColor = option.toneColor;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: const Color(0xFF0E1324).withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: toneColor.withValues(alpha: 0.58),
              width: 1.1,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: toneColor.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${option.emoji} ${option.style}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: toneColor,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: toneColor,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GalgameMiniAction extends StatelessWidget {
  const _GalgameMiniAction({
    super.key,
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: accent.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: accent),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
