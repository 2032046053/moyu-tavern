import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';

// ═══════════════════════════════════════════════════════════════════
// 1. 立绘「摸摸头 / 捏捏脸 / 戳戳肩」轻量互动彩蛋（PortraitPokeOverlay）
// ═══════════════════════════════════════════════════════════════════

class PortraitPokeOverlay extends StatefulWidget {
  const PortraitPokeOverlay({
    super.key,
    required this.characterName,
    required this.accentColor,
    required this.child,
    this.enabled = true,
    this.bubbleTopOffset = 14.0,
    this.onPokeBonus,
  });

  final String characterName;
  final Color accentColor;
  final Widget child;
  final bool enabled;
  /// 互动台词气泡与爱心飘字的顶部安全偏移（避免遮挡桌面立绘顶栏按钮）
  final double bubbleTopOffset;
  final ValueChanged<String>? onPokeBonus;

  @override
  State<PortraitPokeOverlay> createState() => _PortraitPokeOverlayState();
}

class _PortraitPokeOverlayState extends State<PortraitPokeOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _wobbleCtrl;
  DateTime? _lastPokeAt;
  Timer? _bubbleTimer;
  String? _speechBubble;
  String _burstEmoji = '💕';
  Offset? _tapPos;
  int _pokeCount = 0;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    _wobbleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
  }

  @override
  void dispose() {
    _bubbleTimer?.cancel();
    _wobbleCtrl.dispose();
    super.dispose();
  }

  void _handleTap(TapUpDetails details, Size size) {
    if (!widget.enabled || size.height <= 0) return;
    final now = DateTime.now();
    if (_lastPokeAt != null &&
        now.difference(_lastPokeAt!) < const Duration(milliseconds: 1100)) {
      return;
    }
    _lastPokeAt = now;
    _pokeCount++;
    HapticFeedback.lightImpact();

    final ratioY = (details.localPosition.dy / size.height).clamp(0.0, 1.0);
    final name = widget.characterName;
    final String zone;
    final List<String> lines;
    final String emoji;

    if (ratioY < 0.36) {
      zone = 'head';
      emoji = '💖';
      lines = <String>[
        '唔……突然摸头什么的，头发都要被你揉乱啦！',
        '（轻轻蹭了蹭你的掌心）……只准摸这一会儿哦。',
        '喂，$name 可不是小猫啦……不过手感还行吧？',
      ];
    } else if (ratioY < 0.62) {
      zone = 'cheek';
      emoji = '✨';
      lines = <String>[
        '呀！干嘛突然戳我脸呀，耳朵都要红了！',
        '哼，手这么凉还来捏脸，待会儿要罚你请喝热饮。',
        '别闹啦……正经讲剧情呢，怎么老爱逗我呀。',
      ];
    } else {
      zone = 'shoulder';
      emoji = '💫';
      lines = <String>[
        '怎么啦？轻轻拉我衣袖是有悄悄话要说吗？',
        '嗯哼，我在认真听呢，随时都可以继续我们的故事。',
        '悄悄戳我一下，是想让我离你再近一点嘛？',
      ];
    }

    final line = lines[(_pokeCount - 1) % lines.length];
    if (!_isWidgetTest) {
      _wobbleCtrl.forward(from: 0);
    }

    _bubbleTimer?.cancel();
    setState(() {
      _speechBubble = line;
      _burstEmoji = emoji;
      _tapPos = details.localPosition;
    });
    widget.onPokeBonus?.call(zone);

    if (!_isWidgetTest) {
      _bubbleTimer = Timer(const Duration(milliseconds: 2600), () {
        if (mounted) {
          setState(() {
            _speechBubble = null;
            _tapPos = null;
          });
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          key: const Key('portrait_poke_detector'),
          behavior: HitTestBehavior.translucent,
          onTapUp: (d) => _handleTap(d, size),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              AnimatedBuilder(
                animation: _wobbleCtrl,
                builder: (_, child) {
                  final t = _wobbleCtrl.value;
                  final dx = t == 0
                      ? 0.0
                      : math.sin(t * math.pi * 4) * (1.0 - t) * 5.0;
                  final scale = t == 0
                      ? 1.0
                      : 1.0 + math.sin(t * math.pi) * 0.018;
                  return Transform.translate(
                    offset: Offset(dx, 0),
                    child: Transform.scale(scale: scale, child: child),
                  );
                },
                child: widget.child,
              ),
              if (_tapPos != null)
                Positioned(
                  left: (_tapPos!.dx - 16).clamp(8.0, math.max(8.0, size.width - 40)),
                  top: (_tapPos!.dy - 28).clamp(
                    math.max(8.0, widget.bubbleTopOffset),
                    math.max(math.max(8.0, widget.bubbleTopOffset), size.height - 40),
                  ),
                  child: IgnorePointer(
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey<int>(_pokeCount),
                      tween: Tween<double>(begin: 0.0, end: 1.0),
                      duration: const Duration(milliseconds: 650),
                      builder: (_, v, child) => Opacity(
                        opacity: (1.0 - v * 0.85).clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, -v * 26),
                          child: Transform.scale(
                            scale: 0.85 + v * 0.4,
                            child: child,
                          ),
                        ),
                      ),
                      child: Text(
                        _burstEmoji,
                        style: const TextStyle(fontSize: 22),
                      ),
                    ),
                  ),
                ),
              if (_speechBubble != null)
                Positioned(
                  left: 12,
                  right: 12,
                  top: widget.bubbleTopOffset,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        key: const Key('portrait_poke_speech_bubble'),
                        constraints: const BoxConstraints(maxWidth: 320),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: widget.accentColor.withValues(alpha: 0.65),
                            width: 1.1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: widget.accentColor.withValues(alpha: 0.28),
                              blurRadius: 14,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Text(
                          '$_burstEmoji $_speechBubble',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12.2,
                            height: 1.4,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 2. 好感变化 `+♥` 飘字微动效 & 羁绊里程碑贺卡
// ═══════════════════════════════════════════════════════════════════

class BondMilestoneInfo {
  const BondMilestoneInfo({
    required this.threshold,
    required this.title,
    required this.emoji,
  });

  final int threshold;
  final String title;
  final String emoji;

  static const List<BondMilestoneInfo> all = <BondMilestoneInfo>[
    BondMilestoneInfo(threshold: 60, title: '熟稔知己', emoji: '🌸'),
    BondMilestoneInfo(threshold: 75, title: '心动暧昧', emoji: '💓'),
    BondMilestoneInfo(threshold: 85, title: '倾心相许', emoji: '💖'),
    BondMilestoneInfo(threshold: 95, title: '灵魂挚爱', emoji: '💍'),
  ];

  static BondMilestoneInfo? crossed(int before, int after) {
    if (after <= before) return null;
    for (final m in all.reversed) {
      if (before < m.threshold && after >= m.threshold) {
        return m;
      }
    }
    return null;
  }
}

/// 监听好感度数值变动并在气泡/顶栏附近飘出 `+3 ♥` 动效与里程碑解锁轻贺卡
class AffectionDeltaOverlay extends StatefulWidget {
  const AffectionDeltaOverlay({
    super.key,
    required this.characterId,
    required this.characterName,
    required this.affinity,
    required this.accentColor,
    this.onSnapMilestonePolaroid,
  });

  final String characterId;
  final String characterName;
  final int? affinity;
  final Color accentColor;
  final VoidCallback? onSnapMilestonePolaroid;

  @override
  State<AffectionDeltaOverlay> createState() => _AffectionDeltaOverlayState();
}

class _AffectionDeltaOverlayState extends State<AffectionDeltaOverlay> {
  int? _lastAffinity;
  int? _delta;
  BondMilestoneInfo? _milestone;
  int _seq = 0;
  Timer? _hideTimer;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    _lastAffinity = widget.affinity;
  }

  @override
  void didUpdateWidget(covariant AffectionDeltaOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.characterId != widget.characterId) {
      _hideTimer?.cancel();
      _lastAffinity = widget.affinity;
      _delta = null;
      _milestone = null;
      return;
    }
    final next = widget.affinity;
    final prev = _lastAffinity;
    if (next != null && prev != null && next != prev) {
      final diff = next - prev;
      final hitMilestone = BondMilestoneInfo.crossed(prev, next);
      _lastAffinity = next;
      _hideTimer?.cancel();
      setState(() {
        _seq++;
        _delta = diff;
        _milestone = hitMilestone;
      });
      if (!_isWidgetTest) {
        _hideTimer = Timer(
          Duration(milliseconds: hitMilestone != null ? 5200 : 2400),
          () {
            if (mounted) {
              setState(() {
                _delta = null;
                _milestone = null;
              });
            }
          },
        );
      }
    } else if (prev == null && next != null) {
      _lastAffinity = next;
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_delta == null && _milestone == null) return const SizedBox.shrink();
    final isPositive = (_delta ?? 0) >= 0;
    final badgeColor = isPositive ? widget.accentColor : const Color(0xFF94A3B8);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_delta != null)
          IgnorePointer(
            child: TweenAnimationBuilder<double>(
              key: ValueKey<String>('aff_delta_$_seq'),
              tween: Tween<double>(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 520),
              curve: Curves.easeOutBack,
              builder: (_, v, child) => Opacity(
                opacity: v.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, (1.0 - v) * 14),
                  child: child,
                ),
              ),
              child: Container(
                key: const Key('affection_delta_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: badgeColor.withValues(alpha: 0.36),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Text(
                  isPositive
                      ? '♥ 羁绊好感 +$_delta（当前 ${widget.affinity}）'
                      : '💔 羁绊好感 $_delta（当前 ${widget.affinity}）',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        if (_milestone != null) ...[
          const SizedBox(height: 6),
          Container(
            key: const Key('bond_milestone_card'),
            constraints: const BoxConstraints(maxWidth: 344),
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  widget.accentColor.withValues(alpha: 0.94),
                  const Color(0xFF7C69EF).withValues(alpha: 0.92),
                ],
              ),
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: widget.accentColor.withValues(alpha: 0.35),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_milestone!.emoji, style: const TextStyle(fontSize: 20)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '羁绊里程碑解锁 · ${_milestone!.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        '与 ${widget.characterName} 的好感度突破 ${_milestone!.threshold}！',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.2,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onSnapMilestonePolaroid != null)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      _hideTimer?.cancel();
                      setState(() {
                        _delta = null;
                        _milestone = null;
                      });
                      widget.onSnapMilestonePolaroid!();
                    },
                    child: const Text(
                      '拍纪念照',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                IconButton(
                  key: const Key('bond_milestone_close_btn'),
                  tooltip: '收起贺卡',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  onPressed: () {
                    _hideTimer?.cancel();
                    setState(() {
                      _delta = null;
                      _milestone = null;
                    });
                  },
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 3. 现实时间感知 & 生日慢递/拍立得彩蛋横幅
// ═══════════════════════════════════════════════════════════════════

@immutable
class RealtimeEasterEggPayload {
  const RealtimeEasterEggPayload({
    required this.occasion,
    required this.emoji,
    required this.title,
    required this.message,
    required this.characterId,
    required this.characterName,
    required this.portraitUrl,
    required this.accentColor,
    required this.actionRoute,
    required this.actionLabel,
  });

  final String occasion;
  final String emoji;
  final String title;
  final String message;
  final String characterId;
  final String characterName;
  final String portraitUrl;
  final Color accentColor;
  final String actionRoute;
  final String actionLabel;

  factory RealtimeEasterEggPayload.fromJson(Map<String, dynamic> json) {
    Color parseAccent(String raw) {
      final hex = raw.trim();
      if (hex.startsWith('#') && hex.length == 7) {
        final v = int.tryParse('FF${hex.substring(1)}', radix: 16);
        if (v != null) return Color(v);
      }
      return const Color(0xFFFB7299);
    }

    return RealtimeEasterEggPayload(
      occasion: (json['occasion'] ?? 'none').toString(),
      emoji: (json['emoji'] ?? '✨').toString(),
      title: (json['title'] ?? '墨屿彩蛋').toString(),
      message: (json['message'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '墨屿伴侣').toString(),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      accentColor: parseAccent((json['accentColor'] ?? '#FB7299').toString()),
      actionRoute: (json['actionRoute'] ?? '/letters').toString(),
      actionLabel: (json['actionLabel'] ?? '去看看').toString(),
    );
  }
}

class RealtimeEasterEggService {
  static const String birthdayPrefKey = 'moyu_user_birthday_mmdd_v1';
  static const String _dismissedKey = 'moyu_easter_egg_dismissed_v1';

  static Future<String> loadSavedBirthday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(birthdayPrefKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> saveBirthday(String mmdd) async {
    final clean = mmdd.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (clean.isEmpty) {
        await prefs.remove(birthdayPrefKey);
      } else {
        await prefs.setString(birthdayPrefKey, clean);
      }
    } catch (_) {}
    if (TavernApiClient.instance.hasToken) {
      unawaited(
        TavernApiClient.instance
            .patchJson('/api/auth/desktop-prefs', {'birthdayMmDd': clean})
            .catchError((_) => const <String, dynamic>{}),
      );
    }
  }

  static Future<void> markDismissedToday(String occasion) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final dayKey =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_$occasion';
      await prefs.setString(_dismissedKey, dayKey);
    } catch (_) {}
  }

  static Future<bool> isDismissedToday(String occasion) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final dayKey =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_$occasion';
      return prefs.getString(_dismissedKey) == dayKey;
    } catch (_) {
      return false;
    }
  }

  static Future<RealtimeEasterEggPayload?> checkNow({
    DateTime? nowOverride,
    String? fallbackCharacterId,
    String? fallbackCharacterName,
    String? fallbackPortraitUrl,
    String? birthdayOverride,
  }) async {
    final now = nowOverride ?? DateTime.now();
    final yyyy = now.year.toString().padLeft(4, '0');
    final mm = now.month.toString().padLeft(2, '0');
    final dd = now.day.toString().padLeft(2, '0');
    final dateStr = '$yyyy-$mm-$dd';
    final mmdd = '$mm-$dd';
    final bday = (birthdayOverride ?? await loadSavedBirthday()).trim();

    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/easter-eggs/check',
          {
            'clientHour': now.hour,
            'clientDate': dateStr,
            'clientWeekday': now.weekday,
            'birthdayMmDd': bday,
            if ((fallbackCharacterId ?? '').isNotEmpty)
              'characterId': fallbackCharacterId,
          },
        );
        if (res['triggered'] == true) {
          final payload = RealtimeEasterEggPayload.fromJson(res);
          if (await isDismissedToday(payload.occasion)) return null;
          return payload;
        }
        return null;
      } catch (_) {
        // 回退本地零网络感知彩蛋
      }
    }

    final charName =
        (fallbackCharacterName ?? '').trim().isNotEmpty ? fallbackCharacterName! : '星野 奏';
    final charId = fallbackCharacterId ?? '';
    final portrait = fallbackPortraitUrl ?? '';

    if (bday.isNotEmpty && bday == mmdd) {
      if (await isDismissedToday('birthday')) return null;
      return RealtimeEasterEggPayload(
        occasion: 'birthday',
        emoji: '🎂',
        title: '生日快乐！专属慢递与拍立得已送达',
        message: '$charName 悄悄在墨屿慢递为你准备了一封生日手写信与金色纪念拍立得～',
        characterId: charId,
        characterName: charName,
        portraitUrl: portrait,
        accentColor: const Color(0xFFFB7299),
        actionRoute: '/letters',
        actionLabel: '去拆生日信',
      );
    }
    if (now.hour >= 0 && now.hour <= 4) {
      if (await isDismissedToday('late_night')) return null;
      return RealtimeEasterEggPayload(
        occasion: 'late_night',
        emoji: '🥛',
        title: '凌晨 ${now.hour.toString().padLeft(2, '0')} 点啦 · 夜深关怀',
        message: '$charName 给你端来了一杯刚温好的热牛奶：「这么晚怎么还没睡呀？早点休息哦。」',
        characterId: charId,
        characterName: charName,
        portraitUrl: portrait,
        accentColor: const Color(0xFF7C69EF),
        actionRoute: charId.isNotEmpty ? '/chat/$charId' : '/fun-hub',
        actionLabel: '晚安小聊',
      );
    }
    if (now.weekday == DateTime.friday && now.hour >= 18) {
      if (await isDismissedToday('friday_night')) return null;
      return RealtimeEasterEggPayload(
        occasion: 'friday_night',
        emoji: '🥂',
        title: '周五微醺之夜 · 辛苦一周啦',
        message: '$charName 替你留好了窗边卡座，今晚推门进来放松开启新剧情吧！',
        characterId: charId,
        characterName: charName,
        portraitUrl: portrait,
        accentColor: const Color(0xFFF59E0B),
        actionRoute: charId.isNotEmpty ? '/chat/$charId' : '/fun-hub',
        actionLabel: '入座开聊',
      );
    }
    return null;
  }
}

class RealtimeEasterEggCard extends StatelessWidget {
  const RealtimeEasterEggCard({
    super.key,
    required this.payload,
    required this.onAction,
    required this.onDismiss,
  });

  final RealtimeEasterEggPayload payload;
  final VoidCallback onAction;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compactNarrow = constraints.maxWidth < 380;
        final avatarWidget = payload.portraitUrl.trim().isNotEmpty
            ? ClipOval(
                child: SizedBox(
                  width: compactNarrow ? 34 : 40,
                  height: compactNarrow ? 34 : 40,
                  child: TavernPortraitImage(
                    source: payload.portraitUrl,
                    enableVideo: false,
                    enableAnimation: false,
                    maxDecodeWidth: 120,
                  ),
                ),
              )
            : Text(
                payload.emoji,
                style: TextStyle(fontSize: compactNarrow ? 22 : 26),
              );

        final closeButton = IconButton(
          tooltip: '今日收起',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
          onPressed: onDismiss,
          icon: Icon(
            Icons.close_rounded,
            size: 16,
            color: tokens.secondaryText,
          ),
        );

        final actionButton = FilledButton.tonal(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            minimumSize: const Size(0, 30),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
          onPressed: onAction,
          child: Text(
            payload.actionLabel,
            style: const TextStyle(fontSize: 11.8, fontWeight: FontWeight.w700),
          ),
        );

        return Container(
          key: const Key('realtime_easter_egg_card'),
          padding: EdgeInsets.symmetric(
            horizontal: compactNarrow ? 11 : 14,
            vertical: compactNarrow ? 9 : 11,
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                payload.accentColor.withValues(alpha: tokens.isDark ? 0.24 : 0.14),
                tokens.surfaceElevated.withValues(alpha: 0.92),
              ],
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: payload.accentColor.withValues(alpha: 0.45),
            ),
          ),
          child: compactNarrow
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        avatarWidget,
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${payload.emoji} ${payload.title}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.0,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                payload.message,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.8,
                                  height: 1.38,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 4),
                        closeButton,
                      ],
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerRight,
                      child: actionButton,
                    ),
                  ],
                )
              : Row(
                  children: [
                    avatarWidget,
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${payload.emoji} ${payload.title}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.4,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            payload.message,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    actionButton,
                    const SizedBox(width: 4),
                    closeButton,
                  ],
                ),
        );
      },
    );
  }
}

/// 可直接嵌入大厅/游乐厅顶部的自包含彩蛋插槽（无触发时 0 高度占位；测试环境下仅在显式传入 nowOverride 时触发，绝不因系统时段产生测试抖动）
class RealtimeEasterEggSlot extends StatefulWidget {
  const RealtimeEasterEggSlot({
    super.key,
    this.fallbackCharacterId,
    this.fallbackCharacterName,
    this.fallbackPortraitUrl,
    this.nowOverride,
    this.birthdayOverride,
    this.padding = const EdgeInsets.only(bottom: 12),
  });

  final String? fallbackCharacterId;
  final String? fallbackCharacterName;
  final String? fallbackPortraitUrl;
  final DateTime? nowOverride;
  final String? birthdayOverride;
  final EdgeInsetsGeometry padding;

  @override
  State<RealtimeEasterEggSlot> createState() => _RealtimeEasterEggSlotState();
}

class _RealtimeEasterEggSlotState extends State<RealtimeEasterEggSlot> {
  RealtimeEasterEggPayload? _payload;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    if (!_isWidgetTest || widget.nowOverride != null) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final res = await RealtimeEasterEggService.checkNow(
      nowOverride: widget.nowOverride,
      fallbackCharacterId: widget.fallbackCharacterId,
      fallbackCharacterName: widget.fallbackCharacterName,
      fallbackPortraitUrl: widget.fallbackPortraitUrl,
      birthdayOverride: widget.birthdayOverride,
    );
    if (mounted && res != null) {
      setState(() => _payload = res);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _payload;
    if (item == null) return const SizedBox.shrink();
    return Padding(
      padding: widget.padding,
      child: RealtimeEasterEggCard(
        payload: item,
        onAction: () {
          final route = item.actionRoute.trim();
          if (route.isNotEmpty) {
            context.push(route);
          }
        },
        onDismiss: () {
          unawaited(RealtimeEasterEggService.markDismissedToday(item.occasion));
          setState(() => _payload = null);
        },
      ),
    );
  }
}
