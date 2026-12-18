import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../chat/presentation/widgets/rich_rp_text.dart';

/// 呼出三端通用的「正文 / 对话 / 内心旁白 独立排版工坊」弹窗
/// - 桌面宽屏：居中高定琉璃对话框
/// - 手机 / 平板竖屏：圆角底部抽屉
Future<void> showRpTypographyStudioSheet(
  BuildContext context, {
  RpTextRole initialRole = RpTextRole.dialogue,
}) async {
  final isDesktop = isDesktopTavernLayout(context);
  if (isDesktop) {
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final tokens = dialogCtx.tavernTokens;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 28,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740, maxHeight: 780),
            child: Container(
              key: const Key('rp_typography_studio_dialog'),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withOpacityCompat(0.97),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: tokens.isDark
                      ? Colors.white.withOpacityCompat(0.12)
                      : tokens.glassBorder,
                  width: 0.9,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacityCompat(
                      tokens.isDark ? 0.45 : 0.16,
                    ),
                    blurRadius: 34,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: _RpStudioShell(
                initialRole: initialRole,
                isDesktop: true,
                onClose: () => Navigator.of(dialogCtx).pop(),
              ),
            ),
          ),
        );
      },
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      final tokens = sheetCtx.tavernTokens;
      return Container(
        key: const Key('rp_typography_studio_sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.88,
        ),
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: tokens.secondaryText.withOpacityCompat(0.28),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Expanded(
                child: _RpStudioShell(
                  initialRole: initialRole,
                  isDesktop: false,
                  onClose: () => Navigator.of(sheetCtx).pop(),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _RpStudioShell extends ConsumerWidget {
  const _RpStudioShell({
    required this.initialRole,
    required this.isDesktop,
    required this.onClose,
  });

  final RpTextRole initialRole;
  final bool isDesktop;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            isDesktop ? 20 : 16,
            isDesktop ? 16 : 10,
            10,
            10,
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.text_fields_rounded,
                  size: 19,
                  color: tokens.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '正文 · 对话 · 内心 独立排版工坊',
                      style: TextStyle(
                        fontSize: isDesktop ? 16.5 : 15.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '三类文字完全分开配置字体、颜色、粗细、字号与正斜体风格',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.2,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                key: const Key('rp_typography_reset_btn'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  ref.read(uiPreferencesProvider.notifier).resetRpTextStyles();
                },
                icon: const Icon(Icons.restart_alt_rounded, size: 16),
                label: const Text(
                  '恢复默认',
                  style: TextStyle(fontSize: 12.4, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: onClose,
                icon: Icon(
                  Icons.close_rounded,
                  size: 20,
                  color: tokens.secondaryText,
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: tokens.glassBorder),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              isDesktop ? 20 : 16,
              14,
              isDesktop ? 20 : 16,
              22,
            ),
            child: RpTypographyStudioPanel(initialRole: initialRole),
          ),
        ),
      ],
    );
  }
}

/// 三元独立排版编辑器面板（实时剧场预览 + 正文/对话/内心三分离控制）
class RpTypographyStudioPanel extends ConsumerStatefulWidget {
  const RpTypographyStudioPanel({
    super.key,
    this.initialRole = RpTextRole.dialogue,
  });

  final RpTextRole initialRole;

  @override
  ConsumerState<RpTypographyStudioPanel> createState() =>
      _RpTypographyStudioPanelState();
}

class _RpTypographyStudioPanelState
    extends ConsumerState<RpTypographyStudioPanel> {
  late RpTextRole _activeRole = widget.initialRole;
  final TextEditingController _hexController = TextEditingController();
  String? _hexError;

  static const String _previewSampleText =
      '她耳根通红，却依然咬着下唇，轻轻扯住你的衣袖。\n\n'
      '{白露·绯羽}「看、看什么看……灵力还差好多才满呢，先帮我把打结的尾毛顺开！」\n\n'
      '(白露·绯羽：*反正刚才他都说了想要我……现在这样应该不算本尊太急切吧？*)';

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(uiPreferencesProvider);
    _syncHexField(_styleForRole(prefs, _activeRole));
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  RpTextStyleConfig _styleForRole(UiPreferences prefs, RpTextRole role) {
    return switch (role) {
      RpTextRole.prose => prefs.proseStyle,
      RpTextRole.dialogue => prefs.dialogueStyle,
      RpTextRole.thought => prefs.thoughtStyle,
    };
  }

  void _syncHexField(RpTextStyleConfig style) {
    final desired = style.colorValue == null
        ? ''
        : RpTextStyleConfig.formatHexColor(style.colorValue!);
    if (_hexController.text != desired) {
      _hexController.text = desired;
    }
  }

  void _updateActiveStyle(
    RpTextStyleConfig Function(RpTextStyleConfig latest) transform,
  ) {
    final latestPrefs = ref.read(uiPreferencesProvider);
    final latest = _styleForRole(latestPrefs, _activeRole);
    ref
        .read(uiPreferencesProvider.notifier)
        .setRpStyleForRole(_activeRole, transform(latest));
  }

  void _applyHexInput() {
    final raw = _hexController.text.trim();
    if (raw.isEmpty) {
      setState(() => _hexError = null);
      _updateActiveStyle((s) => s.copyWith(clearColor: true));
      return;
    }
    final parsed = RpTextStyleConfig.parseHexColorValue(raw);
    if (parsed == null) {
      setState(() => _hexError = '请输入 6 位色号，如 #D9487A');
      return;
    }
    setState(() => _hexError = null);
    _updateActiveStyle((s) => s.copyWith(colorValue: parsed));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final current = _styleForRole(prefs, _activeRole);

    Color resolvedSwatchColor(RpTextRole role, RpTextStyleConfig cfg) {
      if (cfg.customColor != null) return cfg.customColor!;
      return switch (role) {
        RpTextRole.prose => tokens.primaryText,
        RpTextRole.dialogue => tokens.dialogueAccent,
        RpTextRole.thought => tokens.narrationText,
      };
    }

    return ValueListenableBuilder<Set<TavernFontPreset>>(
      valueListenable: tavernLoadingFontsNotifier,
      builder: (context, loadingSet, _) {
        return Column(
          key: const Key('rp_typography_studio_panel'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. 顶部剧场实景实时预览卡
            Container(
              key: const Key('rp_typography_live_preview'),
              padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
              decoration: BoxDecoration(
                color: tokens.isDark
                    ? Colors.black.withOpacityCompat(0.28)
                    : tokens.scaffoldBg.withOpacityCompat(0.92),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: tokens.accent.withOpacityCompat(0.26),
                  width: 0.9,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8.5,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.accent.withOpacityCompat(0.15),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '实时剧情预览',
                          style: TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w700,
                            color: tokens.accent,
                          ),
                        ),
                      ),
                      for (final r in RpTextRole.values)
                        _PreviewLegendDot(
                          label:
                              '${r.shortLabel} ${_styleForRole(prefs, r).fontSize.toStringAsFixed(1)}',
                          color: resolvedSwatchColor(
                            r,
                            _styleForRole(prefs, r),
                          ),
                          active: _activeRole == r,
                          tokens: tokens,
                        ),
                    ],
                  ),
                  const SizedBox(height: 11),
                  RichRpText(
                    text: _previewSampleText,
                    fontSize: prefs.proseStyle.fontSize,
                    lineHeight: prefs.lineHeight,
                    isStreaming: false,
                    globalFontPreset: prefs.fontPreset,
                    proseStyle: prefs.proseStyle,
                    dialogueStyle: prefs.dialogueStyle,
                    thoughtStyle: prefs.thoughtStyle,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // 2. 三元独立分段切换栏（正文文本 / 人物对话 / 内心旁白）
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: tokens.isDark
                    ? Colors.white.withOpacityCompat(0.06)
                    : tokens.accent.withOpacityCompat(0.07),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: tokens.glassBorder.withOpacityCompat(0.55),
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  for (final role in RpTextRole.values)
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          key: Key('rp_role_tab_${role.name}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _activeRole = role;
                              _hexError = null;
                            });
                            _syncHexField(_styleForRole(prefs, role));
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: _activeRole == role
                                  ? tokens.accent
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: _activeRole == role
                                  ? [
                                      BoxShadow(
                                        color: tokens.accent
                                            .withOpacityCompat(0.28),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _activeRole == role
                                        ? Colors.white
                                        : resolvedSwatchColor(
                                            role,
                                            _styleForRole(prefs, role),
                                          ),
                                    border: Border.all(
                                      color:
                                          Colors.white.withOpacityCompat(0.55),
                                      width: 0.7,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    role.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.0,
                                      fontWeight: _activeRole == role
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      color: _activeRole == role
                                          ? Colors.white
                                          : tokens.primaryText,
                                    ),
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
            const SizedBox(height: 6),
            Text(
              '当前独立调整「${_activeRole.label}」：${_activeRole.description}（完全独立，不影响其他两项）',
              style: TextStyle(
                fontSize: 12.2,
                color: tokens.secondaryText,
              ),
            ),

            const SizedBox(height: 14),

            // 3. 独立字号大小（12.0 ~ 24.0 pt）
            _StudioSectionHeader(
              title: '${_activeRole.shortLabel}字号',
              trailing: '${current.fontSize.toStringAsFixed(1)} pt',
              tokens: tokens,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                _MiniStepBtn(
                  icon: Icons.remove_rounded,
                  tokens: tokens,
                  onTap: () => _updateActiveStyle(
                    (s) => s.copyWith(fontSize: s.fontSize - 0.5),
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 7.5),
                    ),
                    child: Slider(
                      key: Key('rp_size_slider_${_activeRole.name}'),
                      value: current.fontSize.clamp(12.0, 24.0),
                      min: 12.0,
                      max: 24.0,
                      divisions: 24,
                      activeColor: tokens.accent,
                      onChanged: (v) => _updateActiveStyle(
                        (s) => s.copyWith(fontSize: v),
                      ),
                    ),
                  ),
                ),
                _MiniStepBtn(
                  icon: Icons.add_rounded,
                  tokens: tokens,
                  onTap: () => _updateActiveStyle(
                    (s) => s.copyWith(fontSize: s.fontSize + 0.5),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),

            // 4. 独立粗细与风格（正体 / 斜体）
            _StudioSectionHeader(
              title: '${_activeRole.shortLabel}粗细与风格',
              trailing:
                  '${current.weight.label} · ${current.italic ? "斜体" : "正体"}',
              tokens: tokens,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                for (final w in RpFontWeightOption.values)
                  ChoiceChip(
                    key: Key('rp_weight_chip_${_activeRole.name}_${w.name}'),
                    label: Text(
                      w.label,
                      style: TextStyle(
                        fontSize: 12.6,
                        fontWeight: w.fontWeight,
                        color: current.weight == w
                            ? Colors.white
                            : tokens.primaryText,
                      ),
                    ),
                    selected: current.weight == w,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    selectedColor: tokens.accent,
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      _updateActiveStyle((s) => s.copyWith(weight: w));
                    },
                  ),
                const SizedBox(width: 4),
                ChoiceChip(
                  key: Key('rp_style_normal_${_activeRole.name}'),
                  label: Text(
                    '正体',
                    style: TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w600,
                      color:
                          !current.italic ? Colors.white : tokens.primaryText,
                    ),
                  ),
                  selected: !current.italic,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  selectedColor: tokens.secondaryAccent,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    _updateActiveStyle((s) => s.copyWith(italic: false));
                  },
                ),
                ChoiceChip(
                  key: Key('rp_style_italic_${_activeRole.name}'),
                  label: Text(
                    '斜体',
                    style: TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w600,
                      fontStyle: FontStyle.italic,
                      color: current.italic ? Colors.white : tokens.primaryText,
                    ),
                  ),
                  selected: current.italic,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  selectedColor: tokens.secondaryAccent,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    _updateActiveStyle((s) => s.copyWith(italic: true));
                  },
                ),
              ],
            ),

            const SizedBox(height: 16),

            // 5. 独立颜色选择（跟随主题 + 14 款高定色板 + 自由输入 #RRGGBB）
            _StudioSectionHeader(
              title: '${_activeRole.shortLabel}颜色',
              trailing: current.colorValue == null
                  ? '跟随当前主题'
                  : RpTextStyleConfig.formatHexColor(current.colorValue!),
              tokens: tokens,
            ),
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  key: Key('rp_color_auto_${_activeRole.name}'),
                  label: Text(
                    '跟随主题',
                    style: TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w600,
                      color: current.colorValue == null
                          ? Colors.white
                          : tokens.primaryText,
                    ),
                  ),
                  selected: current.colorValue == null,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  selectedColor: tokens.accent,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    _hexController.clear();
                    setState(() => _hexError = null);
                    _updateActiveStyle((s) => s.copyWith(clearColor: true));
                  },
                ),
                for (final swatch in kRpTypographyColorSwatches)
                  _ColorDotButton(
                    key: Key(
                      'rp_color_swatch_${_activeRole.name}_${swatch.color.toARGB32().toRadixString(16)}',
                    ),
                    color: swatch.color,
                    tooltip: swatch.name,
                    selected: current.colorValue == swatch.color.toARGB32(),
                    accentRing: tokens.accent,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final hex = RpTextStyleConfig.formatHexColor(
                        swatch.color.toARGB32(),
                      );
                      _hexController.text = hex;
                      setState(() => _hexError = null);
                      _updateActiveStyle(
                        (s) => s.copyWith(colorValue: swatch.color.toARGB32()),
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: resolvedSwatchColor(_activeRole, current),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.glassBorder, width: 1),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const Key('rp_color_hex_input'),
                    controller: _hexController,
                    style: TextStyle(
                      fontSize: 13.0,
                      color: tokens.primaryText,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 9,
                      ),
                      hintText: '自定义色号，如 #E11D48（留空跟随主题）',
                      hintStyle: TextStyle(
                        fontSize: 12.2,
                        color: tokens.secondaryText.withOpacityCompat(0.75),
                      ),
                      errorText: _hexError,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: tokens.glassBorder),
                      ),
                    ),
                    onSubmitted: (_) => _applyHexInput(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('rp_color_hex_apply_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: _applyHexInput,
                  child: const Text(
                    '应用色号',
                    style: TextStyle(fontSize: 12.6, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),

            // 6. 独立字体风格（跟随界面 + 10 款精选正版字体）
            _StudioSectionHeader(
              title: '${_activeRole.shortLabel}字体',
              trailing: current.fontPreset == null
                  ? '跟随界面（${prefs.fontPreset.label}）'
                  : current.fontPreset!.label,
              tokens: tokens,
            ),
            const SizedBox(height: 9),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                ChoiceChip(
                  key: Key('rp_font_chip_${_activeRole.name}_inherit'),
                  label: Text(
                    '跟随界面',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: current.fontPreset == null
                          ? Colors.white
                          : tokens.primaryText,
                    ),
                  ),
                  selected: current.fontPreset == null,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  selectedColor: tokens.accent,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    _updateActiveStyle((s) => s.copyWith(clearFontPreset: true));
                  },
                ),
                for (final font in TavernFontPreset.values)
                  ChoiceChip(
                    key: Key('rp_font_chip_${_activeRole.name}_${font.name}'),
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          font.label,
                          style: TextStyle(
                            fontFamily:
                                font.resolvePrimaryFamily(forProse: true),
                            fontFamilyFallback:
                                font.resolveFallbackFamilies(forProse: true),
                            locale: const Locale('zh', 'CN'),
                            fontSize: 12.6,
                            fontWeight: current.fontPreset == font
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: current.fontPreset == font
                                ? Colors.white
                                : tokens.primaryText,
                          ),
                        ),
                        if (loadingSet.contains(font)) ...[
                          const SizedBox(width: 5),
                          SizedBox(
                            width: 10,
                            height: 10,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.6,
                              color: current.fontPreset == font
                                  ? Colors.white
                                  : tokens.accent,
                            ),
                          ),
                        ],
                      ],
                    ),
                    selected: current.fontPreset == font,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    selectedColor: tokens.accent,
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      _updateActiveStyle((s) => s.copyWith(fontPreset: font));
                    },
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// 嵌入「聊天室右侧抽屉」与「外观与设置」的三元排版快捷摘要入口卡
class RpTypographyQuickCard extends ConsumerWidget {
  const RpTypographyQuickCard({
    super.key,
    this.accentColor,
    this.onBeforeOpen,
  });

  final Color? accentColor;
  final VoidCallback? onBeforeOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final accent = accentColor ?? tokens.accent;

    Color dotColorFor(RpTextRole role, RpTextStyleConfig cfg) {
      if (cfg.customColor != null) return cfg.customColor!;
      return switch (role) {
        RpTextRole.prose => tokens.primaryText,
        RpTextRole.dialogue => tokens.dialogueAccent,
        RpTextRole.thought => tokens.narrationText,
      };
    }

    String summaryFor(RpTextStyleConfig cfg) {
      final fontName = cfg.fontPreset?.label ?? '随界面';
      final styleStr = cfg.italic ? '斜体' : '正体';
      return '$fontName · ${cfg.fontSize.toStringAsFixed(1)} · ${cfg.weight.label}$styleStr';
    }

    final rows = <(RpTextRole, RpTextStyleConfig)>[
      (RpTextRole.prose, prefs.proseStyle),
      (RpTextRole.dialogue, prefs.dialogueStyle),
      (RpTextRole.thought, prefs.thoughtStyle),
    ];

    return Container(
      key: const Key('rp_typography_quick_card'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withOpacityCompat(
          tokens.isDark ? 0.55 : 0.78,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: accent.withOpacityCompat(0.26),
          width: 0.85,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.palette_outlined, size: 16, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '正文 / 对话 / 内心 独立样式',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              TextButton(
                key: const Key('open_rp_typography_studio_btn'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  onBeforeOpen?.call();
                  showRpTypographyStudioSheet(context);
                },
                child: Text(
                  '自定义 ›',
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final (role, cfg) in rows)
            InkWell(
              key: Key('rp_quick_row_${role.name}'),
              borderRadius: BorderRadius.circular(9),
              onTap: () {
                onBeforeOpen?.call();
                showRpTypographyStudioSheet(context, initialRole: role);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
                child: Row(
                  children: [
                    Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: dotColorFor(role, cfg),
                        border: Border.all(
                          color: tokens.glassBorder,
                          width: 0.8,
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      role.label,
                      style: TextStyle(
                        fontSize: 12.4,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        summaryFor(cfg),
                        maxLines: 1,
                        textAlign: TextAlign.right,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.8,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 15,
                      color: tokens.secondaryText.withOpacityCompat(0.75),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StudioSectionHeader extends StatelessWidget {
  const _StudioSectionHeader({
    required this.title,
    required this.trailing,
    required this.tokens,
  });

  final String title;
  final String trailing;
  final TavernThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 13.6,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const Spacer(),
        Text(
          trailing,
          style: TextStyle(
            fontSize: 12.4,
            fontWeight: FontWeight.w600,
            color: tokens.accent,
          ),
        ),
      ],
    );
  }
}

class _PreviewLegendDot extends StatelessWidget {
  const _PreviewLegendDot({
    required this.label,
    required this.color,
    required this.active,
    required this.tokens,
  });

  final String label;
  final Color color;
  final bool active;
  final TavernThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: active
            ? tokens.accent.withOpacityCompat(0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active
              ? tokens.accent.withOpacityCompat(0.45)
              : tokens.glassBorder.withOpacityCompat(0.45),
          width: 0.7,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.4,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? tokens.accent : tokens.secondaryText,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniStepBtn extends StatelessWidget {
  const _MiniStepBtn({
    required this.icon,
    required this.tokens,
    required this.onTap,
  });

  final IconData icon;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: tokens.surfaceGlass,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: tokens.glassBorder, width: 0.8),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 17, color: tokens.primaryText),
        ),
      ),
    );
  }
}

class _ColorDotButton extends StatelessWidget {
  const _ColorDotButton({
    super.key,
    required this.color,
    required this.tooltip,
    required this.selected,
    required this.accentRing,
    required this.onTap,
  });

  final Color color;
  final String tooltip;
  final bool selected;
  final Color accentRing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: TavernPressScale(
          pressedScale: 0.90,
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 28,
              height: 28,
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color:
                      selected ? accentRing : Colors.grey.withOpacityCompat(0.35),
                  width: selected ? 2.2 : 1.0,
                ),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color,
                ),
                child: selected
                    ? Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: color.computeLuminance() > 0.6
                            ? Colors.black87
                            : Colors.white,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
