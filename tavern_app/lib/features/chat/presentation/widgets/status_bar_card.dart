import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';

/// 原生毛玻璃角色状态栏卡片（替代粗糙 HTML 状态栏，支持一键折叠）
class StatusBarCard extends ConsumerStatefulWidget {
  const StatusBarCard({
    super.key,
    required this.status,
    required this.accentColor,
    required this.blur,
    this.showAffinity = true,
  });

  final CharacterStatusData status;
  final Color accentColor;
  final double blur;
  final bool showAffinity;

  @override
  ConsumerState<StatusBarCard> createState() => _StatusBarCardState();
}

class _StatusBarCardState extends ConsumerState<StatusBarCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final status = widget.status;
    final isDesktop = MediaQuery.sizeOf(context).width >= 960;

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: GestureDetector(
        onTap: () => setState(() => _expanded = !_expanded),
        child: GlassSurface(
          enableBlur: false,
          borderRadius: BorderRadius.circular(14),
          color: tokens.isDark
              ? Colors.black.withOpacityCompat(0.32)
              : tokens.surfaceElevated.withOpacityCompat(0.86),
          borderColor: widget.accentColor.withOpacityCompat(0.28),
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? 13 : 12,
            vertical: isDesktop ? 10 : 9,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 顶部紧凑状态条（默认展示，按实际容器宽度自适应，避免窄屏气泡下溢出）
              LayoutBuilder(
                builder: (context, constraints) {
                  final compactRow = constraints.maxWidth < 210;
                  final timeMaxW = compactRow
                      ? (constraints.maxWidth * 0.34).clamp(44.0, 72.0)
                      : (isDesktop ? 104.0 : 88.0);
                  return Row(
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: isDesktop ? 14.5 : 13,
                        color: widget.accentColor,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        flex: compactRow ? 1 : 0,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: timeMaxW),
                          child: Text(
                            status.timeText,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isDesktop ? 12.6 : 11.5,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: compactRow ? 4 : 8),
                      Icon(
                        Icons.place_outlined,
                        size: isDesktop ? 14.5 : 13,
                        color: widget.accentColor,
                      ),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          status.location,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: isDesktop ? 12.6 : 11.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                      if (widget.showAffinity) ...[
                        SizedBox(width: compactRow ? 4 : 8),
                        // 好感度数值胶囊
                        Container(
                          key: const Key('status_bar_affinity_pill'),
                          padding: EdgeInsets.symmetric(
                            horizontal: compactRow ? 5.5 : (isDesktop ? 8.5 : 7),
                            vertical: isDesktop ? 2.5 : 2,
                          ),
                          decoration: BoxDecoration(
                            color: widget.accentColor.withOpacityCompat(0.18),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.favorite_rounded,
                                size: isDesktop ? 12.5 : 11,
                                color: widget.accentColor,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '${status.affinity}',
                                style: TextStyle(
                                  fontSize: isDesktop ? 12.4 : 11,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(width: 2),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: isDesktop ? 18 : 16,
                        color: tokens.secondaryText,
                      ),
                    ],
                  );
                },
              ),

              // 展开后的详细信息（心情 + 好感度条 + 内心独白）
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 220),
                sizeCurve: Curves.easeOutCubic,
                crossFadeState: _expanded
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                firstChild: const SizedBox.shrink(),
                secondChild: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前心境：${status.mood}',
                        style: TextStyle(
                          fontSize: isDesktop ? 13.2 : 12,
                          color: tokens.primaryText,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (widget.showAffinity) ...[
                        const SizedBox(height: 6),
                        ClipRRect(
                          key: const Key('status_bar_affinity_bar'),
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: (status.affinity / 100).clamp(0.0, 1.0),
                            minHeight: 5,
                            backgroundColor: tokens.glassBorder,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              widget.accentColor,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Builder(
                        builder: (ctx) {
                          final prefs = ref.watch(uiPreferencesProvider);
                          final thoughtResolved =
                              prefs.thoughtStyle.resolveTextStyle(
                            role: RpTextRole.thought,
                            tokens: tokens,
                            globalFontPreset: prefs.fontPreset,
                            lineHeight: 1.5,
                            fontSizeOverride: (prefs.thoughtStyle.fontSize - 1.5)
                                .clamp(12.2, 16.5),
                          );
                          return Text(
                            status.innerThought,
                            locale: const Locale('zh', 'CN'),
                            style: thoughtResolved,
                          );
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
    );
  }
}
