import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../chat/presentation/widgets/styled_message_bubble.dart';
import '../../../companion/presentation/companion_model_tile.dart';
import '../../../companion/presentation/companion_preferences.dart';

/// 打开「消息气泡与纯透背景定制工坊」自适应弹窗
Future<void> showChatBubbleStyleStudio(
  BuildContext context, {
  Color? accentColor,
  String? previewPortraitSource,
  bool companionMode = false,
}) {
  return showTavernAdaptiveModal<void>(
    context: context,
    desktopMaxWidth: 620,
    desktopMaxHeightFactor: 0.90,
    builder: (modalCtx) => _ChatBubbleStyleStudioModal(
      companionMode: companionMode,
      accentColor: accentColor,
      previewPortraitSource: previewPortraitSource,
    ),
  );
}

/// 嵌入设置页与聊天室右侧控制台的「气泡样式与纯透背景」快捷入口卡片
class ChatBubbleStyleQuickCard extends ConsumerWidget {
  const ChatBubbleStyleQuickCard({
    super.key,
    this.accentColor,
    this.previewPortraitSource,
  });

  final Color? accentColor;
  final String? previewPortraitSource;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final accent = accentColor ?? tokens.accent;
    final isPureStage =
        prefs.chatStageOpacity <= 0.02 && prefs.backdropDim <= 0.02;

    return Container(
      key: const Key('bubble_style_quick_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withOpacityCompat(0.86),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: accent.withOpacityCompat(0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 17, color: accent),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '消息气泡与背景透明工坊',
                      style: TextStyle(
                        fontSize: 13.6,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '当前：${prefs.bubbleStyle.displayLabel} · 舞台底纱 ${(prefs.chatStageOpacity * 100).round()}% · 遮罩 ${(prefs.backdropDim * 100).round()}%',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 迷你双气泡 + 立绘背景实时预览条
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 82,
              child: _BubbleStageLivePreview(
                accentColor: accent,
                previewPortraitSource: previewPortraitSource,
                compact: true,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('open_bubble_style_studio_btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => showChatBubbleStyleStudio(
                  context,
                  accentColor: accent,
                  previewPortraitSource: previewPortraitSource,
                ),
                icon: const Icon(Icons.palette_outlined, size: 15),
                label: const Text(
                  '定制自己/角色气泡',
                  style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('quick_pure_transparent_stage_btn'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: isPureStage ? accent : tokens.primaryText,
                  side: BorderSide(
                    color: isPureStage
                        ? accent.withOpacityCompat(0.75)
                        : tokens.glassBorder,
                  ),
                  backgroundColor:
                      isPureStage ? accent.withOpacityCompat(0.12) : null,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  if (isPureStage) {
                    prefsNotifier.setChatStageOpacity(0.22);
                    prefsNotifier.setBackdropDim(0.32);
                  } else {
                    prefsNotifier.applyPureTransparentStageMode();
                  }
                },
                icon: Icon(
                  isPureStage
                      ? Icons.visibility_rounded
                      : Icons.auto_fix_high_rounded,
                  size: 14.5,
                ),
                label: Text(
                  isPureStage ? '已 0% 纯透赏立绘' : '一键 0% 透明看立绘',
                  style: const TextStyle(
                    fontSize: 12.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BubbleStageLivePreview extends ConsumerWidget {
  final UiPreferences? companionPrefs;

  const _BubbleStageLivePreview({
    this.companionPrefs,
    required this.accentColor,
    this.previewPortraitSource,
    this.compact = false,
  });

  final Color accentColor;
  final String? previewPortraitSource;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = companionPrefs ?? ref.watch<UiPreferences>(uiPreferencesProvider);
    final stageOpacity = prefs.chatStageOpacity.clamp(0.0, 1.0);
    final dim = prefs.backdropDim.clamp(0.0, 0.85);
    final aiStyle = prefs.bubbleStyle.aiBubble;
    final userStyle = prefs.bubbleStyle.userBubble;
    final aiLook = TavernStyledBubbleContainer.resolveTextLook(
      companionMode: companionPrefs != null,
      style: aiStyle,
      isUser: false,
      accentColor: accentColor,
      tokens: tokens,
    );
    final userLook = TavernStyledBubbleContainer.resolveTextLook(
      companionMode: companionPrefs != null,
      style: userStyle,
      isUser: true,
      accentColor: accentColor,
      tokens: tokens,
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        TavernPortraitImage(
          source: previewPortraitSource ?? TavernPortraitImage.seraphinaPortrait,
          enableVideo: false,
          enableLive2d: false,
          maxDecodeWidth: 640,
          alignment: const Alignment(0, -0.35),
          fit: BoxFit.cover,
        ),
        if (dim > 0.01)
          DecoratedBox(
            decoration: BoxDecoration(
              color: (tokens.isDark ? Colors.black : tokens.scaffoldBg)
                  .withOpacityCompat((dim * 0.85).clamp(0.0, 0.82)),
            ),
          ),
        if (stageOpacity > 0.02)
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surfaceElevated
                  .withOpacityCompat((stageOpacity * 0.72).clamp(0.0, 0.82)),
            ),
          ),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14,
            vertical: compact ? 8 : 12,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TavernStyledBubbleContainer(
                  style: aiStyle,
                  isUser: false,
                  accentColor: accentColor,
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 13,
                    vertical: compact ? 5 : 8,
                  ),
                  child: Text(
                    compact ? '今晚的月色真清透呢～' : '「背景完全透明时，后面的立绘就能纤毫毕现啦。」',
                    maxLines: compact ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? 11.4 : 13.0,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                      color: aiLook.textColorOverride ?? tokens.primaryText,
                      shadows: aiLook.textShadows,
                    ),
                  ),
                ),
              ),
              SizedBox(height: compact ? 6 : 9),
              Align(
                alignment: Alignment.centerRight,
                child: TavernStyledBubbleContainer(
                  style: userStyle,
                  isUser: true,
                  accentColor: accentColor,
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 13,
                    vertical: compact ? 5 : 8,
                  ),
                  child: Text(
                    compact ? '这样看立绘舒服多了！' : '气泡样式也能按喜好分开调，太高级了！',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? 11.4 : 13.0,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                      color: userLook.textColorOverride ?? Colors.white,
                      shadows: userLook.textShadows,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ChatBubbleStyleStudioModal extends ConsumerStatefulWidget {
  final bool companionMode;

  const _ChatBubbleStyleStudioModal({
    required this.companionMode,
    this.accentColor,
    this.previewPortraitSource,
  });

  final Color? accentColor;
  final String? previewPortraitSource;

  @override
  ConsumerState<_ChatBubbleStyleStudioModal> createState() =>
      _ChatBubbleStyleStudioModalState();
}

class _ChatBubbleStyleStudioModalState
    extends ConsumerState<_ChatBubbleStyleStudioModal> {
  bool _editingUserSide = false; // false = 角色气泡, true = 我的气泡

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final companion = widget.companionMode
        ? ref.watch(companionPreferencesProvider).asData?.value
        : null;
    if (widget.companionMode && companion == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final prefs = companion ?? ref.watch<UiPreferences>(uiPreferencesProvider);
    final companionCtrl = widget.companionMode
        ? ref.read(companionPreferencesProvider.notifier)
        : null;
    final prefsNotifier = widget.companionMode
        ? null
        : ref.read(uiPreferencesProvider.notifier);
    final accent = widget.accentColor ?? tokens.accent;
    final sideStyle = _editingUserSide
        ? prefs.bubbleStyle.userBubble
        : prefs.bubbleStyle.aiBubble;

    void updateSide(ChatBubbleSideStyle next) {
      if (companionCtrl != null) {
        companionCtrl.save(prefs.copyWith(
          bubbleStyle: prefs.bubbleStyle.copyWith(
            presetId: 'custom',
            userBubble: _editingUserSide ? next : null,
            aiBubble: _editingUserSide ? null : next,
          ),
        ));
      } else if (_editingUserSide) {
        prefsNotifier!.setUserBubbleStyle(next);
      } else {
        prefsNotifier!.setAiBubbleStyle(next);
      }
    }

    final isPureStage =
        prefs.chatStageOpacity <= 0.02 && prefs.backdropDim <= 0.02;

    return Container(
      key: const Key('bubble_style_studio_modal'),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: tokens.glassBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 顶部标题栏
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: accent.withOpacityCompat(0.16),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    alignment: Alignment.center,
                    child: Icon(Icons.bubble_chart_rounded,
                        size: 19, color: accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.companionMode
                              ? '伴侣好友设置'
                              : '消息气泡与纯透背景工坊',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                        Text(
                          widget.companionMode
                              ? '适用于所有伴侣好友'
                              : '自己气泡与角色气泡完全独立定制 · 背景可调至 0% 透明直看立绘',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.6,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                    ),
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      if (companionCtrl != null) {
                        companionCtrl.save(CompanionPreferences.defaults.copyWith(
                          cinematicRevealGeneration: prefs.cinematicRevealGeneration,
                        ));
                      } else {
                        prefsNotifier!.resetBubbleAndStageStyle();
                      }
                    },
                    child: Text(
                      widget.companionMode ? '重置外观' : '重置',
                      style: const TextStyle(fontSize: 12.2),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                  ),
                ],
              ),
            ),

            // 固定实景高清立绘预览舞台
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: SizedBox(
                  height: widget.companionMode ? 108 : 142,
                  child: _BubbleStageLivePreview(
                    compact: widget.companionMode,
                    companionPrefs: companion,
                    accentColor: accent,
                    previewPortraitSource: widget.previewPortraitSource,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),

            // 可滚动精细定制区
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (companionCtrl != null) ...[
                      Material(
                        type: MaterialType.transparency,
                        child: Column(
                          children: [
                            const CompanionModelTile(),
                            SwitchListTile.adaptive(
                              key: const Key('companion_reveal_switch'),
                              contentPadding: EdgeInsets.zero,
                              title: Text('静谧赏画·成文浮现',
                                  style: TextStyle(fontSize: 14, color: tokens.primaryText)),
                              subtitle: Text('回复时隐去聊天，生成后逐条浮现',
                                  style: TextStyle(fontSize: 12, color: tokens.secondaryText)),
                              value: prefs.cinematicRevealGeneration,
                              onChanged: (v) => companionCtrl.save(
                                prefs.copyWith(cinematicRevealGeneration: v),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 16),
                    ],
                    // 1. 一键纯透背景 + 6 套高定风格预设
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Text(
                          '精选风格方案（一键套用）',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        ActionChip(
                          key: const Key('bubble_studio_pure_transparent_btn'),
                          avatar: Icon(
                            isPureStage
                                ? Icons.check_circle_rounded
                                : Icons.auto_awesome_rounded,
                            size: 15,
                            color: accent,
                          ),
                          label: Text(
                            isPureStage ? '已开启 0% 纯透背景' : '一键 0% 透明赏立绘',
                            style: TextStyle(
                              fontSize: 11.8,
                              fontWeight: FontWeight.w700,
                              color: isPureStage ? accent : tokens.primaryText,
                            ),
                          ),
                          backgroundColor: isPureStage
                              ? accent.withOpacityCompat(0.15)
                              : tokens.surfaceGlass,
                          side: BorderSide(
                            color: isPureStage
                                ? accent.withOpacityCompat(0.6)
                                : tokens.glassBorder,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            if (companionCtrl != null) {
                              companionCtrl.save(prefs.copyWith(backdropDim: 0));
                            } else {
                              prefsNotifier!.applyPureTransparentStageMode();
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 76,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: ChatBubbleStylePreset.catalog.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          final preset = ChatBubbleStylePreset.catalog[idx];
                          final selected = prefs.bubbleStyle.presetId == preset.id;
                          return Material(
                            color: selected
                                ? accent.withOpacityCompat(0.16)
                                : tokens.surfaceGlass.withOpacityCompat(0.75),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: BorderSide(
                                color: selected ? accent : tokens.glassBorder,
                                width: selected ? 1.5 : 1.0,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: Key('bubble_preset_${preset.id}'),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                if (companionCtrl != null) {
                                  companionCtrl.applyPreset(preset);
                                } else {
                                  prefsNotifier!.applyBubblePreset(
                                    preset,
                                    applyBackdropHints: true,
                                  );
                                }
                              },
                              child: SizedBox(
                                width: 126,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Row(
                                        children: [
                                          Text(preset.emoji,
                                              style:
                                                  const TextStyle(fontSize: 14)),
                                          const SizedBox(width: 5),
                                          Expanded(
                                            child: Text(
                                              preset.label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.8,
                                                fontWeight: FontWeight.w700,
                                                color: selected
                                                    ? accent
                                                    : tokens.primaryText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        preset.subtitle,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.6,
                                          height: 1.25,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                    const Divider(height: 22),

                    // 2. 聊天背景与舞台透明度控制（可直拉 0% 全透明无模糊）
                    if (prefsNotifier != null) ...[
                      Text(
                        '聊天背景与舞台通透度（拉到 0% 完整直看高清立绘）',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _StudioSlider(
                        key: const Key('studio_chat_stage_opacity_slider'),
                        label: '聊天主舞台底纱浓度',
                        valueText: prefs.chatStageOpacity <= 0.02
                            ? '0% · 全透明零模糊'
                            : '${(prefs.chatStageOpacity * 100).round()}%',
                        value: prefs.chatStageOpacity.clamp(0.0, 1.0),
                        min: 0.0,
                        max: 1.0,
                        accent: accent,
                        onChanged: prefsNotifier.setChatStageOpacity,
                      ),
                    ],
                    _StudioSlider(
                      key: const Key('studio_backdrop_dim_slider'),
                      label: '背景立绘压暗遮罩',
                      valueText: prefs.backdropDim <= 0.01
                          ? '0% · 原画无遮罩'
                          : '${(prefs.backdropDim * 100).round()}%',
                      value: prefs.backdropDim.clamp(0.0, 0.85),
                      min: 0.0,
                      max: 0.85,
                      accent: accent,
                      onChanged: companionCtrl != null
                          ? (v) => companionCtrl.save(prefs.copyWith(backdropDim: v))
                          : prefsNotifier!.setBackdropDim,
                    ),

                    const Divider(height: 22),

                    // 3. 角色气泡 / 我的气泡 完全独立定制
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<bool>(
                        showSelectedIcon: false,
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          padding: WidgetStatePropertyAll(
                            EdgeInsets.symmetric(horizontal: 6),
                          ),
                        ),
                        segments: const [
                          ButtonSegment<bool>(
                            value: false,
                            label: Text(
                              '角色气泡',
                              key: Key('bubble_tab_ai'),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.6),
                            ),
                            icon: Icon(Icons.auto_awesome_outlined, size: 15),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            label: Text(
                              '我的气泡',
                              key: Key('bubble_tab_user'),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.6),
                            ),
                            icon: Icon(Icons.person_outline_rounded, size: 15),
                          ),
                        ],
                        selected: {_editingUserSide},
                        onSelectionChanged: (s) {
                          HapticFeedback.selectionClick();
                          setState(() => _editingUserSide = s.first);
                        },
                      ),
                    ),
                    const SizedBox(height: 12),

                    if (widget.companionMode) ...[
                      _CompanionTextColors(
                        isUser: _editingUserSide,
                        style: sideStyle,
                        onChanged: updateSide,
                      ),
                      const SizedBox(height: 12),
                    ],
                    // 精选配色色板
                    Text(
                      _editingUserSide ? '我的气泡配色' : '角色气泡配色',
                      style: TextStyle(
                        fontSize: 12.8,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: ChatBubbleStylePreset.swatches.map((sw) {
                        final isSelected =
                            sideStyle.colorValue == sw.colorValue &&
                                sideStyle.gradientEndColorValue ==
                                    sw.gradientEndColorValue;
                        return Material(
                          color: isSelected
                              ? accent.withOpacityCompat(0.15)
                              : tokens.surfaceGlass.withOpacityCompat(0.75),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: isSelected ? accent : tokens.glassBorder,
                              width: isSelected ? 1.5 : 1.0,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              updateSide(
                                sideStyle.copyWith(
                                  colorValue: sw.colorValue,
                                  clearColor: sw.colorValue == null,
                                  gradientEndColorValue:
                                      sw.gradientEndColorValue,
                                  clearGradientEnd:
                                      sw.gradientEndColorValue == null,
                                ),
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 16,
                                    height: 16,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: sw.gradientEndColorValue == null
                                          ? sw.previewColor
                                          : null,
                                      gradient: sw.gradientEndColorValue != null
                                          ? LinearGradient(
                                              colors: [
                                                Color(sw.colorValue!),
                                                Color(
                                                  sw.gradientEndColorValue!,
                                                ),
                                              ],
                                            )
                                          : null,
                                      border: Border.all(
                                        color: tokens.isDark
                                            ? Colors.white
                                                .withOpacityCompat(0.28)
                                            : Colors.black
                                                .withOpacityCompat(0.22),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    sw.label,
                                    style: TextStyle(
                                      fontSize: 11.8,
                                      fontWeight: isSelected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),

                    const SizedBox(height: 12),

                    // 单侧气泡背景透明度（可拉至 0% 纯透明浮字）
                    _StudioSlider(
                      key: const Key('bubble_side_opacity_slider'),
                      label: _editingUserSide
                          ? '我的气泡不透明度（可拉 0% 透明）'
                          : '角色气泡不透明度（可拉 0% 透明）',
                      valueText: sideStyle.opacity <= 0.02
                          ? '0% · 全透明浮字'
                          : '${(sideStyle.opacity * 100).round()}%',
                      value: sideStyle.opacity.clamp(0.0, 1.0),
                      min: 0.0,
                      max: 1.0,
                      accent: accent,
                      onChanged: (v) => updateSide(sideStyle.copyWith(opacity: v)),
                    ),
                    _StudioSlider(
                      label: '气泡圆角弧度',
                      valueText: '${sideStyle.radius.round()} px',
                      value: sideStyle.radius.clamp(8.0, 26.0),
                      min: 8.0,
                      max: 26.0,
                      accent: accent,
                      onChanged: (v) => updateSide(sideStyle.copyWith(radius: v)),
                    ),

                    const SizedBox(height: 6),

                    // 轮廓形状
                    _StudioChipRow<BubbleTailStyle>(
                      label: '气泡轮廓',
                      values: BubbleTailStyle.values,
                      selected: sideStyle.tailStyle,
                      labelOf: (v) => v.label,
                      accent: accent,
                      onSelect: (v) =>
                          updateSide(sideStyle.copyWith(tailStyle: v)),
                    ),
                    const SizedBox(height: 8),

                    // 描边质感
                    _StudioChipRow<BubbleBorderMode>(
                      label: '描边质感',
                      values: BubbleBorderMode.values,
                      selected: sideStyle.borderMode,
                      labelOf: (v) => v.label,
                      accent: accent,
                      onSelect: (v) =>
                          updateSide(sideStyle.copyWith(borderMode: v)),
                    ),
                    const SizedBox(height: 8),

                    // 立体光影
                    _StudioChipRow<BubbleShadowMode>(
                      label: '投影光晕',
                      values: BubbleShadowMode.values,
                      selected: sideStyle.shadowMode,
                      labelOf: (v) => v.label,
                      accent: accent,
                      onSelect: (v) =>
                          updateSide(sideStyle.copyWith(shadowMode: v)),
                    ),
                    const SizedBox(height: 6),

                    // 顶部水光反射带开关
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '顶部水光高光反射带',
                                style: TextStyle(
                                  fontSize: 13.0,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Text(
                                '为气泡上缘叠加一层通透微光泽，提升玻璃与果冻质感',
                                style: TextStyle(
                                  fontSize: 11.4,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch.adaptive(
                          value: sideStyle.enableGloss,
                          activeTrackColor: accent,
                          onChanged: (v) =>
                              updateSide(sideStyle.copyWith(enableGloss: v)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompanionTextColors extends StatelessWidget {
  const _CompanionTextColors({
    required this.isUser,
    required this.style,
    required this.onChanged,
  });

  final bool isUser;
  final ChatBubbleSideStyle style;
  final ValueChanged<ChatBubbleSideStyle> onChanged;

  static const colors = <String, int?>{
    '自动': null,
    '纯白': 0xFFFFFFFF,
    '墨黑': 0xFF141722,
    '深蓝': 0xFF153367,
    '莓红': 0xFF8B204B,
    '松绿': 0xFF105544,
    '浅粉': 0xFFFFD2E5,
    '淡金': 0xFFFFE6A3,
    '冰蓝': 0xFFBAEAFF,
    '薄荷': 0xFFACF5DE,
  };

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(isUser ? '我的字体颜色' : '角色字体颜色',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                color: tokens.primaryText)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final entry in colors.entries)
              ChoiceChip(
                label: Text(entry.key),
                visualDensity: VisualDensity.compact,
                avatar: entry.value == null ? null : Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(entry.value!),
                    border: Border.all(color: tokens.secondaryText),
                  ),
                ),
                selected: style.textColorValue == entry.value,
                onSelected: (_) => onChanged(style.copyWith(
                  textColorValue: entry.value,
                  clearTextColor: entry.value == null,
                )),
              ),
          ],
        ),
      ],
    );
  }
}

class _StudioSlider extends StatelessWidget {
  const _StudioSlider({
    super.key,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.accent,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final Color accent;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.6,
                  fontWeight: FontWeight.w600,
                  color: tokens.primaryText,
                ),
              ),
            ),
            Text(
              valueText,
              style: TextStyle(
                fontSize: 12.0,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: accent,
            thumbColor: accent,
            overlayColor: accent.withOpacityCompat(0.16),
            trackHeight: 3.2,
          ),
          child: Slider(
            value: value,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _StudioChipRow<T> extends StatelessWidget {
  const _StudioChipRow({
    required this.label,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.accent,
    required this.onSelect,
  });

  final String label;
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final Color accent;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 68,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.4,
              fontWeight: FontWeight.w600,
              color: tokens.secondaryText,
            ),
          ),
        ),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: values.map((v) {
              final isSel = v == selected;
              return ChoiceChip(
                label: Text(
                  labelOf(v),
                  style: TextStyle(
                    fontSize: 11.8,
                    fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                    color: isSel ? Colors.white : tokens.primaryText,
                  ),
                ),
                selected: isSel,
                showCheckmark: false,
                selectedColor: accent,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  onSelect(v);
                },
              );
            }).toList(),
          ),
        ),
      ],
    );
  }
}
