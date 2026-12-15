import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';

/// 呼出三端通用的「字体工坊」弹窗（桌面端居中高定琉璃对话框，移动端底部圆角抽屉）
Future<void> showTavernFontStudioSheet(BuildContext context) async {
  final isDesktop = isDesktopTavernLayout(context);
  if (isDesktop) {
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final tokens = dialogCtx.tavernTokens;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 660, maxHeight: 720),
            child: Container(
              key: const Key('tavern_font_studio_dialog'),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withOpacityCompat(0.96),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: tokens.isDark
                      ? Colors.white.withOpacityCompat(0.12)
                      : tokens.glassBorder,
                  width: 0.9,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacityCompat(
                      tokens.isDark ? 0.42 : 0.14,
                    ),
                    blurRadius: 32,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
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
                            Icons.font_download_rounded,
                            size: 18,
                            color: tokens.accent,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '阅读与界面字体工坊',
                                style: TextStyle(
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                '10 款正版风格字体 · 电脑 / 安卓 / 网页三端实时热切换',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(dialogCtx).pop(),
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
                  const Flexible(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(20, 14, 20, 20),
                      child: TavernFontInlineSelector(),
                    ),
                  ),
                ],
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
        key: const Key('tavern_font_studio_sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.84,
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
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 10, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.font_download_rounded,
                      size: 19,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '阅读与界面字体工坊',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          Text(
                            '10 款正版开源字体 · 首次切换自动云端缓存',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(sheetCtx).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),
              const Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(16, 14, 16, 22),
                  child: TavernFontInlineSelector(),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 完整 10 款字体实时预览选择器（内嵌于「外观与设置」页与「字体工坊」弹窗）
class TavernFontInlineSelector extends ConsumerWidget {
  const TavernFontInlineSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final activeFont = prefs.fontPreset;

    return ValueListenableBuilder<int>(
      valueListenable: tavernFontVersionNotifier,
      builder: (context, _, __) => ValueListenableBuilder<Set<TavernFontPreset>>(
        valueListenable: tavernLoadingFontsNotifier,
        builder: (context, loadingSet, _) {
          final isActiveLoading = loadingSet.contains(activeFont);
          return Column(
            key: const Key('tavern_font_inline_selector'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部实时样字剧场预览卡
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      tokens.accent.withOpacityCompat(
                        tokens.isDark ? 0.14 : 0.08,
                      ),
                      tokens.secondaryAccent.withOpacityCompat(
                        tokens.isDark ? 0.08 : 0.05,
                      ),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(0.28),
                    width: 0.85,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          flex: 0,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 168),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.accent.withOpacityCompat(0.18),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '当前字体 · ${activeFont.label}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.accent,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            activeFont.badge,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.2,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (isActiveLoading)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: tokens.accent,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                '载入字形中…',
                                style: TextStyle(
                                  fontSize: 12.0,
                                  color: tokens.accent,
                                ),
                              ),
                            ],
                          )
                        else
                          Text(
                            '字号 ${prefs.fontSize.toStringAsFixed(1)}',
                            style: TextStyle(
                              fontSize: 12.2,
                              color: tokens.secondaryText,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      activeFont.samplePreview,
                      style: TextStyle(
                        fontFamily: activeFont.resolvePrimaryFamily(),
                        fontFamilyFallback:
                            activeFont.resolveFallbackFamilies(),
                        fontSize: prefs.fontSize.clamp(14.0, 19.0),
                        height: 1.55,
                        color: tokens.primaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // 10 款精选字体双列自适应卡片网
              LayoutBuilder(
                builder: (ctx, box) {
                  final cols = box.maxWidth >= 460 ? 2 : 1;
                  final itemW =
                      cols == 2 ? (box.maxWidth - 10) / 2 : box.maxWidth;
                  return Wrap(
                    spacing: 10,
                    runSpacing: 9,
                    children: TavernFontPreset.values.map((font) {
                      final selected = activeFont == font;
                      final loading = loadingSet.contains(font);
                      final ready = isTavernFontReady(font);
                      return SizedBox(
                        width: itemW,
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            key: Key('font_preset_card_${font.name}'),
                            borderRadius: BorderRadius.circular(14),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              prefsNotifier.setFontPreset(font);
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                              decoration: BoxDecoration(
                                color: selected
                                    ? tokens.accent.withOpacityCompat(
                                        tokens.isDark ? 0.18 : 0.11,
                                      )
                                    : tokens.surfaceGlass.withOpacityCompat(
                                        tokens.isDark ? 0.42 : 0.68,
                                      ),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: selected
                                      ? tokens.accent.withOpacityCompat(0.82)
                                      : tokens.glassBorder,
                                  width: selected ? 1.35 : 0.8,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          font.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontFamily:
                                                font.resolvePrimaryFamily(),
                                            fontFamilyFallback:
                                                font.resolveFallbackFamilies(),
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w700,
                                            color: selected
                                                ? tokens.accent
                                                : tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      if (loading)
                                        SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: tokens.accent,
                                          ),
                                        )
                                      else if (selected)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6.5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: tokens.accent,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: const Text(
                                            '使用中',
                                            style: TextStyle(
                                              fontSize: 11.4,
                                              fontWeight: FontWeight.w700,
                                              color: Colors.white,
                                            ),
                                          ),
                                        )
                                      else
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: tokens.accent
                                                .withOpacityCompat(0.11),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            ready ? font.badge : '${font.badge} · 云端',
                                            style: TextStyle(
                                              fontSize: 11.4,
                                              fontWeight: FontWeight.w600,
                                              color: tokens.accent,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    font.description,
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
                          ),
                        ),
                      );
                    }).toList(),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 聊天室侧栏（桌面端右栏 + 移动端抽屉）紧凑「阅读字体」快速切换条
class TavernFontQuickSection extends ConsumerWidget {
  const TavernFontQuickSection({
    super.key,
    required this.accentColor,
  });

  final Color accentColor;

  static const List<TavernFontPreset> _quickPresets = [
    TavernFontPreset.systemDefault,
    TavernFontPreset.lxgwWenKai,
    TavernFontPreset.zcoolXiaoWei,
    TavernFontPreset.notoSerif,
    TavernFontPreset.zcoolKuaiLe,
    TavernFontPreset.maShanZheng,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);

    return ValueListenableBuilder<Set<TavernFontPreset>>(
      valueListenable: tavernLoadingFontsNotifier,
      builder: (context, loadingSet, _) {
        final displayList = <TavernFontPreset>[
          ..._quickPresets,
          if (!_quickPresets.contains(prefs.fontPreset)) prefs.fontPreset,
        ];
        return Column(
          key: const Key('chat_drawer_font_quick_section'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '阅读字体',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  prefs.fontPreset.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: accentColor,
                  ),
                ),
                const Spacer(),
                TextButton(
                  key: const Key('open_font_studio_btn'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => showTavernFontStudioSheet(context),
                  child: Text(
                    '全部 ${TavernFontPreset.values.length} 款 ›',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: displayList.map((font) {
                final sel = prefs.fontPreset == font;
                final loading = loadingSet.contains(font);
                return ChoiceChip(
                  key: Key('quick_font_chip_${font.name}'),
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        font.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                          color: sel ? Colors.white : tokens.primaryText,
                        ),
                      ),
                      if (loading) ...[
                        const SizedBox(width: 5),
                        SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: sel ? Colors.white : accentColor,
                          ),
                        ),
                      ],
                    ],
                  ),
                  selected: sel,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selectedColor: accentColor,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    prefsNotifier.setFontPreset(font);
                  },
                );
              }).toList(),
            ),
          ],
        );
      },
    );
  }
}
