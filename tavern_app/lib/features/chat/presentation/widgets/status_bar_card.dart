import 'package:flutter/material.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';

/// 原生毛玻璃角色状态栏卡片（替代粗糙 HTML 状态栏，支持一键折叠）
class StatusBarCard extends StatefulWidget {
  const StatusBarCard({
    super.key,
    required this.status,
    required this.accentColor,
    required this.blur,
  });

  final CharacterStatusData status;
  final Color accentColor;
  final double blur;

  @override
  State<StatusBarCard> createState() => _StatusBarCardState();
}

class _StatusBarCardState extends State<StatusBarCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final status = widget.status;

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
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 顶部紧凑状态条（默认展示）
              Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 13,
                    color: widget.accentColor,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    flex: 0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 88),
                      child: Text(
                        status.timeText,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.place_outlined,
                    size: 13,
                    color: widget.accentColor,
                  ),
                  const SizedBox(width: 3),
                  Expanded(
                    child: Text(
                      status.location,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // 好感度数值胶囊
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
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
                          size: 11,
                          color: widget.accentColor,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '${status.affinity}',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: tokens.primaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: tokens.secondaryText,
                  ),
                ],
              ),

              // 展开后的详细信息（心情 + 好感度条 + 内心独白）
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 220),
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
                          fontSize: 12,
                          color: tokens.primaryText,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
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
                      const SizedBox(height: 8),
                      Text(
                        status.innerThought,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.45,
                          fontStyle: FontStyle.italic,
                          color: tokens.narrationText,
                        ),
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
