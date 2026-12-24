import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/network/tavern_api_client.dart';
import '../../core/platform/local_subscription_service.dart';
import '../../core/theme/tavern_theme.dart';

/// 额度悬浮胶囊条的移动/定位方式
enum QuotaPillMoveMode {
  freeDrag, // 自由拖拽到窗口任意位置
  snapEdge, // 拖拽松手后自动丝滑吸附贴边
  dockPreset, // 锁定防误触，按预设停靠位固定
}

extension QuotaPillMoveModeMeta on QuotaPillMoveMode {
  String get label => switch (this) {
        QuotaPillMoveMode.freeDrag => '自由拖拽',
        QuotaPillMoveMode.snapEdge => '贴边吸附',
        QuotaPillMoveMode.dockPreset => '固定停靠',
      };

  String get description => switch (this) {
        QuotaPillMoveMode.freeDrag => '按住胶囊可拖到窗口任意位置（含顶栏空白区），自动记住比例',
        QuotaPillMoveMode.snapEdge => '拖动松手后自动吸附到最近的窗口边缘，始终整齐贴边',
        QuotaPillMoveMode.dockPreset => '锁定防误触，从下方 7 个常用停靠位一键切换',
      };

  static QuotaPillMoveMode fromKey(String? raw) {
    for (final v in QuotaPillMoveMode.values) {
      if (v.name == raw) return v;
    }
    return QuotaPillMoveMode.freeDrag;
  }
}

/// 固定停靠预设锚点
enum QuotaPillDockAnchor {
  titleBar,
  topLeft,
  topCenter,
  topRight,
  bottomLeft,
  bottomCenter,
  bottomRight,
}

extension QuotaPillDockAnchorMeta on QuotaPillDockAnchor {
  String get label => switch (this) {
        QuotaPillDockAnchor.titleBar => '顶栏右侧',
        QuotaPillDockAnchor.topLeft => '左上角',
        QuotaPillDockAnchor.topCenter => '顶部居中',
        QuotaPillDockAnchor.topRight => '右上角',
        QuotaPillDockAnchor.bottomLeft => '左下角',
        QuotaPillDockAnchor.bottomCenter => '底部居中',
        QuotaPillDockAnchor.bottomRight => '右下角',
      };

  static QuotaPillDockAnchor fromKey(String? raw) {
    for (final v in QuotaPillDockAnchor.values) {
      if (v.name == raw) return v;
    }
    return QuotaPillDockAnchor.titleBar;
  }
}

@immutable
class QuotaPillColorSwatch {
  const QuotaPillColorSwatch({
    required this.name,
    required this.colorValue,
  });

  final String name;
  final int? colorValue; // null = 自动跟随当前主题毛玻璃配色
}

/// 精选 12 款跨浅色/深色主题高定毛玻璃胶囊底色
const List<QuotaPillColorSwatch> kQuotaPillColorSwatches = [
  QuotaPillColorSwatch(name: '跟随主题', colorValue: null),
  QuotaPillColorSwatch(name: '透白霜雪', colorValue: 0xFFFFFFFF),
  QuotaPillColorSwatch(name: '樱粉琉璃', colorValue: 0xFFFCE7F3),
  QuotaPillColorSwatch(name: '香槟白玉', colorValue: 0xFFFAF6F0),
  QuotaPillColorSwatch(name: '蜜桃奶霜', colorValue: 0xFFFFEDD5),
  QuotaPillColorSwatch(name: '晴空冰雾', colorValue: 0xFFE0F2FE),
  QuotaPillColorSwatch(name: '薄荷玉露', colorValue: 0xFFDCFCE7),
  QuotaPillColorSwatch(name: '丁香柔紫', colorValue: 0xFFF3E8FF),
  QuotaPillColorSwatch(name: '曜夜黑曜', colorValue: 0xFF181A29),
  QuotaPillColorSwatch(name: '星穹墨紫', colorValue: 0xFF261C40),
  QuotaPillColorSwatch(name: '绯夜丝绒', colorValue: 0xFF361826),
  QuotaPillColorSwatch(name: '极光深海', colorValue: 0xFF102436),
];

/// 额度悬浮胶囊条持久化外观与位置配置
@immutable
class QuotaPillPrefs {
  const QuotaPillPrefs({
    this.moveMode = QuotaPillMoveMode.freeDrag,
    this.dockAnchor = QuotaPillDockAnchor.titleBar,
    this.xFraction = 0.78,
    this.yFraction = 0.0,
    this.hasCustomPosition = false,
    this.colorValue,
    this.opacity = 0.78,
    this.compact = false,
    this.collapsed = false,
  });

  static const QuotaPillPrefs defaults = QuotaPillPrefs();

  final QuotaPillMoveMode moveMode;
  final QuotaPillDockAnchor dockAnchor;
  final double xFraction; // 0.0..1.0（在安全可移动区域内的横向比例）
  final double yFraction; // 0.0..1.0（在安全可移动区域内的纵向比例）
  final bool hasCustomPosition;
  final int? colorValue; // null = 跟随主题琉璃底色
  final double opacity; // 0.18..1.0
  final bool compact; // true = 极简显示（5h 88% | 周 75%）
  final bool collapsed; // true = 折叠为迷你呼吸圆点，阅读零干扰

  QuotaPillPrefs copyWith({
    QuotaPillMoveMode? moveMode,
    QuotaPillDockAnchor? dockAnchor,
    double? xFraction,
    double? yFraction,
    bool? hasCustomPosition,
    int? colorValue,
    bool clearColor = false,
    double? opacity,
    bool? compact,
    bool? collapsed,
  }) {
    return QuotaPillPrefs(
      moveMode: moveMode ?? this.moveMode,
      dockAnchor: dockAnchor ?? this.dockAnchor,
      xFraction: (xFraction ?? this.xFraction).clamp(0.0, 1.0),
      yFraction: (yFraction ?? this.yFraction).clamp(0.0, 1.0),
      hasCustomPosition: hasCustomPosition ?? this.hasCustomPosition,
      colorValue: clearColor ? null : (colorValue ?? this.colorValue),
      opacity: (opacity ?? this.opacity).clamp(0.18, 1.0),
      compact: compact ?? this.compact,
      collapsed: collapsed ?? this.collapsed,
    );
  }

  Map<String, dynamic> toJson() => {
        'moveMode': moveMode.name,
        'dockAnchor': dockAnchor.name,
        'xFraction': double.parse(xFraction.toStringAsFixed(4)),
        'yFraction': double.parse(yFraction.toStringAsFixed(4)),
        'hasCustomPosition': hasCustomPosition,
        'colorValue': colorValue,
        'opacity': double.parse(opacity.toStringAsFixed(3)),
        'compact': compact,
        'collapsed': collapsed,
      };

  static QuotaPillPrefs fromJson(dynamic raw) {
    if (raw is! Map) return defaults;
    int? parsedColor;
    final rawColor = raw['colorValue'];
    if (rawColor is int) {
      parsedColor = rawColor;
    } else if (rawColor is String) {
      parsedColor = RpTextStyleConfig.parseHexColorValue(rawColor);
    }
    return QuotaPillPrefs(
      moveMode: QuotaPillMoveModeMeta.fromKey(raw['moveMode']?.toString()),
      dockAnchor:
          QuotaPillDockAnchorMeta.fromKey(raw['dockAnchor']?.toString()),
      xFraction:
          ((raw['xFraction'] as num?)?.toDouble() ?? 0.78).clamp(0.0, 1.0),
      yFraction: ((raw['yFraction'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      hasCustomPosition: raw['hasCustomPosition'] == true,
      colorValue: parsedColor,
      opacity: ((raw['opacity'] as num?)?.toDouble() ?? 0.78).clamp(0.18, 1.0),
      compact: raw['compact'] == true,
      collapsed: raw['collapsed'] == true,
    );
  }

  /// 计算当前视口下胶囊条左上角像素坐标（保证始终完全位于窗口安全区内，缩放窗口不越界）
  Offset resolveOffset({
    required Size viewport,
    required Size pillSize,
    required bool isFullscreen,
    required double titleBarHeight,
  }) {
    const edgePad = 12.0;
    const minTop = 5.0;
    final belowBarTop = isFullscreen ? edgePad : titleBarHeight + 8.0;
    final maxX = (viewport.width - pillSize.width - edgePad).clamp(edgePad, double.infinity);
    final maxY = (viewport.height - pillSize.height - edgePad).clamp(minTop, double.infinity);

    Offset dockOffset(QuotaPillDockAnchor anchor) {
      return switch (anchor) {
        QuotaPillDockAnchor.titleBar => (!isFullscreen && viewport.width >= 1200)
            ? Offset(
                (viewport.width - pillSize.width - 214.0).clamp(edgePad, maxX),
                ((titleBarHeight - pillSize.height) / 2).clamp(3.0, maxY),
              )
            : Offset(maxX, (belowBarTop + 56.0).clamp(minTop, maxY)),
        QuotaPillDockAnchor.topLeft =>
          Offset(edgePad, belowBarTop.clamp(minTop, maxY)),
        QuotaPillDockAnchor.topCenter => Offset(
            ((viewport.width - pillSize.width) / 2).clamp(edgePad, maxX),
            belowBarTop.clamp(minTop, maxY),
          ),
        QuotaPillDockAnchor.topRight =>
          Offset(maxX, belowBarTop.clamp(minTop, maxY)),
        QuotaPillDockAnchor.bottomLeft => Offset(edgePad, maxY),
        QuotaPillDockAnchor.bottomCenter => Offset(
            ((viewport.width - pillSize.width) / 2).clamp(edgePad, maxX),
            maxY,
          ),
        QuotaPillDockAnchor.bottomRight => Offset(maxX, maxY),
      };
    }

    if (moveMode == QuotaPillMoveMode.dockPreset || !hasCustomPosition) {
      return dockOffset(dockAnchor);
    }

    final spanX = (maxX - edgePad).clamp(0.0, double.infinity);
    final spanY = (maxY - minTop).clamp(0.0, double.infinity);
    return Offset(
      edgePad + spanX * xFraction,
      minTop + spanY * yFraction,
    );
  }

  /// 将像素坐标转为相对比例（用于持久化与窗口缩放自适应）
  static ({double xFraction, double yFraction}) offsetToFractions({
    required Offset offset,
    required Size viewport,
    required Size pillSize,
  }) {
    const edgePad = 12.0;
    const minTop = 5.0;
    final maxX = (viewport.width - pillSize.width - edgePad).clamp(edgePad, double.infinity);
    final maxY = (viewport.height - pillSize.height - edgePad).clamp(minTop, double.infinity);
    final spanX = maxX - edgePad;
    final spanY = maxY - minTop;
    return (
      xFraction: spanX <= 1.0 ? 0.0 : ((offset.dx - edgePad) / spanX).clamp(0.0, 1.0),
      yFraction: spanY <= 1.0 ? 0.0 : ((offset.dy - minTop) / spanY).clamp(0.0, 1.0),
    );
  }

  /// 贴边吸附算法：松手后自动吸附到距离最近的左/右/顶/底边
  static ({double xFraction, double yFraction}) snapFractionsToNearestEdge({
    required double xFraction,
    required double yFraction,
  }) {
    final x = xFraction.clamp(0.0, 1.0);
    final y = yFraction.clamp(0.0, 1.0);
    final distLeft = x;
    final distRight = 1.0 - x;
    final distTop = y;
    final distBottom = 1.0 - y;
    final minHoriz = distLeft < distRight ? distLeft : distRight;
    final minVert = distTop < distBottom ? distTop : distBottom;

    if (minHoriz <= minVert) {
      return (xFraction: distLeft <= distRight ? 0.0 : 1.0, yFraction: y);
    }
    return (xFraction: x, yFraction: distTop <= distBottom ? 0.0 : 1.0);
  }
}

/// 额度胶囊外观与位置持久化仓库（单例 + ValueNotifier，零 Navigator 依赖）
class QuotaPillPrefsStore {
  QuotaPillPrefsStore._();
  static final QuotaPillPrefsStore instance = QuotaPillPrefsStore._();

  static const String _storageKey = 'moyu_quota_pill_prefs_v1';

  final ValueNotifier<QuotaPillPrefs> notifier =
      ValueNotifier<QuotaPillPrefs>(QuotaPillPrefs.defaults);

  bool _loaded = false;
  Timer? _saveTimer;

  QuotaPillPrefs get prefs => notifier.value;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_storageKey);
      if (raw != null && raw.trim().isNotEmpty) {
        notifier.value = QuotaPillPrefs.fromJson(jsonDecode(raw));
      }
    } catch (_) {}
  }

  void update(QuotaPillPrefs next) {
    notifier.value = next;
    _schedulePersist(next);
  }

  void reset() {
    update(QuotaPillPrefs.defaults);
  }

  void _schedulePersist(QuotaPillPrefs target) {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 180), () async {
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString(_storageKey, jsonEncode(target.toJson()));
      } catch (_) {}
    });
  }

  @visibleForTesting
  void resetForTest() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _loaded = false;
    notifier.value = QuotaPillPrefs.defaults;
  }
}

/// 高定毛玻璃订阅额度悬浮胶囊（支持跟随主题自适应浅/深琉璃、自定义颜色/透明度与紧凑显示）
class SubscriptionQuotaPill extends StatelessWidget {
  const SubscriptionQuotaPill({
    super.key,
    this.prefsOverride,
    this.quotaOverride,
    this.hovered = false,
    this.dragging = false,
    this.showSettingsHint = false,
    this.onTap,
    this.onSecondaryTap,
  });

  final QuotaPillPrefs? prefsOverride;
  final Map<String, dynamic>? quotaOverride;
  final bool hovered;
  final bool dragging;
  final bool showSettingsHint;
  final VoidCallback? onTap;
  final VoidCallback? onSecondaryTap;

  String _formatFraction(dynamic value) {
    final f = double.tryParse(value?.toString() ?? '');
    if (f == null) return '—';
    return '${(f * 100).round()}%';
  }

  Color _quotaStatusDotColor(dynamic value, {required bool isLightSurface}) {
    final f = double.tryParse(value?.toString() ?? '');
    if (f == null) {
      return isLightSurface
          ? const Color(0xFF94A3B8)
          : const Color(0xFF94A3B8);
    }
    if (f >= 0.5) {
      return isLightSurface
          ? const Color(0xFF10B981)
          : const Color(0xFF6EE7B7);
    }
    if (f >= 0.2) {
      return isLightSurface
          ? const Color(0xFFD97706)
          : const Color(0xFFFBBF24);
    }
    return isLightSurface ? const Color(0xFFE11D48) : const Color(0xFFFB7185);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LocalSubscriptionState>(
      valueListenable: localSubscriptionManager.stateNotifier,
      builder: (context, subState, _) {
        final client = TavernApiClient.instance;
        final activeInApp = subState.isGemini;
        final activeLegacy = client.planKind == 'gemini';
        if (quotaOverride == null && !activeInApp && !activeLegacy) {
          return const SizedBox.shrink();
        }

        final quota = quotaOverride ??
            (activeInApp ? subState.quota : client.geminiQuota) ??
            const <String, dynamic>{};

        return ValueListenableBuilder<QuotaPillPrefs>(
          valueListenable: QuotaPillPrefsStore.instance.notifier,
          builder: (context, storedPrefs, _) {
            final prefs = prefsOverride ?? storedPrefs;
            final themeExt = Theme.of(context).extension<TavernThemeTokens>();
            final isThemeDark = themeExt?.isDark ??
                (Theme.of(context).brightness == Brightness.dark);
            final themeAccent =
                themeExt?.accent ?? const Color(0xFF9FB6FF);

            final Color baseBg;
            if (prefs.colorValue != null) {
              baseBg = Color(prefs.colorValue!);
            } else if (themeExt != null) {
              baseBg = isThemeDark
                  ? Color.lerp(
                      themeExt.surfaceElevated,
                      const Color(0xFF151624),
                      0.35,
                    )!
                  : Color.lerp(
                      Colors.white,
                      themeExt.accent,
                      0.09,
                    )!;
            } else {
              baseBg = isThemeDark
                  ? const Color(0xFF181A29)
                  : const Color(0xFFFCF8FA);
            }

            final isLightSurface = baseBg.computeLuminance() > 0.52;
            final fgPrimary = isLightSurface
                ? const Color(0xFF23252C)
                : const Color(0xFFF8FAFC);
            final fgMuted = isLightSurface
                ? const Color(0xFF5B6170)
                : const Color(0xFFCBD5E1);
            final dividerColor = isLightSurface
                ? const Color(0xFF1E293B).withValues(alpha: 0.14)
                : Colors.white.withValues(alpha: 0.16);
            final borderColor = dragging || hovered
                ? themeAccent.withValues(alpha: isLightSurface ? 0.58 : 0.65)
                : (isLightSurface
                    ? Color.lerp(themeAccent, Colors.white, 0.35)!
                        .withValues(alpha: 0.42)
                    : Colors.white.withValues(alpha: 0.16));

            final fiveH = quota['remaining_5h_fraction'];
            final weekly = quota['remaining_weekly_fraction'];
            final fiveDot =
                _quotaStatusDotColor(fiveH, isLightSurface: isLightSurface);
            final weekDot =
                _quotaStatusDotColor(weekly, isLightSurface: isLightSurface);
            final fiveLabel = prefs.compact
                ? '5h ${_formatFraction(fiveH)}'
                : '5 小时剩余 ${_formatFraction(fiveH)}';
            final weekLabel = prefs.compact
                ? '周 ${_formatFraction(weekly)}'
                : '周额度剩余 ${_formatFraction(weekly)}';

            final canDrag = prefs.moveMode != QuotaPillMoveMode.dockPreset;

            final pillContainer = AnimatedContainer(
              key: const Key('subscription_quota_pill'),
              duration: const Duration(milliseconds: 160),
              padding: prefs.collapsed
                  ? const EdgeInsets.all(7)
                  : EdgeInsets.symmetric(
                      horizontal: prefs.compact ? 10 : 12,
                      vertical: prefs.compact ? 5.5 : 6.5,
                    ),
              decoration: BoxDecoration(
                color: baseBg.withValues(
                  alpha: dragging
                      ? (prefs.opacity + 0.14).clamp(0.0, 0.96)
                      : prefs.opacity,
                ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: borderColor,
                      width: dragging ? 1.15 : 0.85,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isLightSurface
                              ? (dragging ? 0.14 : 0.08)
                              : (dragging ? 0.36 : 0.22),
                        ),
                        blurRadius: dragging ? 18 : 12,
                        offset: Offset(0, dragging ? 6 : 3),
                      ),
                    ],
                  ),
                  child: prefs.collapsed
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7.5,
                              height: 7.5,
                              decoration: BoxDecoration(
                                color: fiveDot,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: fiveDot.withValues(alpha: 0.55),
                                    blurRadius: 5,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            Container(
                              width: 7.5,
                              height: 7.5,
                              decoration: BoxDecoration(
                                color: weekDot,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: weekDot.withValues(alpha: 0.52),
                                    blurRadius: 5,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        )
                      : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (canDrag && (hovered || dragging)) ...[
                        Icon(
                          Icons.drag_indicator_rounded,
                          size: 13,
                          color: fgMuted.withValues(alpha: 0.78),
                        ),
                        const SizedBox(width: 3),
                      ],
                      Container(
                        width: 6.5,
                        height: 6.5,
                        decoration: BoxDecoration(
                          color: fiveDot,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: fiveDot.withValues(alpha: 0.45),
                              blurRadius: 4,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 5.5),
                      Text(
                        fiveLabel,
                        style: TextStyle(
                          fontSize: prefs.compact ? 11.4 : 11.8,
                          fontWeight: FontWeight.w600,
                          color: fgPrimary,
                          decoration: TextDecoration.none,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 1,
                        height: 11,
                        color: dividerColor,
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 6.5,
                        height: 6.5,
                        decoration: BoxDecoration(
                          color: weekDot,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: weekDot.withValues(alpha: 0.42),
                              blurRadius: 4,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 5.5),
                      Text(
                        weekLabel,
                        style: TextStyle(
                          fontSize: prefs.compact ? 11.4 : 11.8,
                          fontWeight: FontWeight.w500,
                          color: fgPrimary,
                          decoration: TextDecoration.none,
                          height: 1.05,
                        ),
                      ),
                      if (showSettingsHint && (hovered || dragging)) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.tune_rounded,
                          size: 13,
                          color: fgMuted,
                        ),
                      ],
                    ],
                  ),
            );

            Widget pillBody = ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: dragging
                  ? pillContainer
                  : BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                      child: pillContainer,
                    ),
            );

            if (onTap != null || onSecondaryTap != null) {
              pillBody = GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                onSecondaryTap: onSecondaryTap,
                child: pillBody,
              );
            }

            return Material(
              type: MaterialType.transparency,
              child: pillBody,
            );
          },
        );
      },
    );
  }
}

/// 桌面端外层可交互额度胶囊浮层：支持自由拖拽、贴边吸附、固定停靠与点击呼出样式自定义面板（零 Navigator 依赖）
class SubscriptionQuotaPillOverlay extends StatefulWidget {
  const SubscriptionQuotaPillOverlay({
    super.key,
    required this.isFullscreen,
    required this.titleBarHeight,
  });

  final bool isFullscreen;
  final double titleBarHeight;

  @override
  State<SubscriptionQuotaPillOverlay> createState() =>
      _SubscriptionQuotaPillOverlayState();
}

class _SubscriptionQuotaPillOverlayState
    extends State<SubscriptionQuotaPillOverlay> {
  final GlobalKey _pillKey = GlobalKey();
  Size _measuredPillSize = const Size(218, 30);
  bool _hovered = false;
  bool _dragging = false;
  Offset? _dragOffset;
  Offset? _panStartBase;
  double _panMovedDistance = 0.0;
  bool _showCustomizer = false;
  bool _refreshingQuota = false;

  static const double _dragActivationSlop = 6.0;

  @override
  void initState() {
    super.initState();
    unawaited(QuotaPillPrefsStore.instance.ensureLoaded());
  }

  void _measurePillNextFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _pillKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final sz = box.size;
        if ((sz.width - _measuredPillSize.width).abs() > 1.0 ||
            (sz.height - _measuredPillSize.height).abs() > 1.0) {
          setState(() => _measuredPillSize = sz);
        }
      }
    });
  }

  void _toggleCustomizer() {
    setState(() => _showCustomizer = !_showCustomizer);
  }

  String _activeColorName(int? colorValue) {
    for (final sw in kQuotaPillColorSwatches) {
      if (sw.colorValue == colorValue) return sw.name;
    }
    return colorValue == null
        ? '跟随主题'
        : RpTextStyleConfig.formatHexColor(colorValue);
  }

  Future<void> _refreshQuota() async {
    if (_refreshingQuota) return;
    setState(() => _refreshingQuota = true);
    try {
      await localSubscriptionManager.refreshGeminiQuota();
    } finally {
      if (mounted) setState(() => _refreshingQuota = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LocalSubscriptionState>(
      valueListenable: localSubscriptionManager.stateNotifier,
      builder: (context, subState, _) {
        final activeInApp = subState.isGemini;
        final activeLegacy = TavernApiClient.instance.planKind == 'gemini';
        if (!activeInApp && !activeLegacy) {
          if (_showCustomizer) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _showCustomizer = false);
            });
          }
          return const SizedBox.shrink();
        }

        return ValueListenableBuilder<QuotaPillPrefs>(
          valueListenable: QuotaPillPrefsStore.instance.notifier,
          builder: (context, prefs, _) {
            _measurePillNextFrame();
            return LayoutBuilder(
              builder: (context, constraints) {
                final viewport = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                if (viewport.width <= 0 || viewport.height <= 0) {
                  return const SizedBox.shrink();
                }

                final resolved = prefs.resolveOffset(
                  viewport: viewport,
                  pillSize: _measuredPillSize,
                  isFullscreen: widget.isFullscreen,
                  titleBarHeight: widget.titleBarHeight,
                );
                final effectiveOffset = _dragging && _dragOffset != null
                    ? _dragOffset!
                    : resolved;
                final canDrag = prefs.moveMode != QuotaPillMoveMode.dockPreset;

                const panelWidth = 318.0;
                final safeTop =
                    widget.isFullscreen ? 12.0 : widget.titleBarHeight + 8.0;
                final spaceBelow = viewport.height -
                    (effectiveOffset.dy + _measuredPillSize.height + 20.0);
                final spaceAbove = effectiveOffset.dy - safeTop - 16.0;
                final openBelow = spaceBelow >= spaceAbove;
                final maxPanelHeight =
                    (openBelow ? spaceBelow : spaceAbove).clamp(180.0, 520.0);
                final panelLeft = (effectiveOffset.dx +
                        _measuredPillSize.width -
                        panelWidth)
                    .clamp(
                  12.0,
                  (viewport.width - panelWidth - 12.0).clamp(12.0, double.infinity),
                );
                final panelTop = openBelow
                    ? (effectiveOffset.dy + _measuredPillSize.height + 8.0)
                    : null;
                final panelBottom = openBelow
                    ? null
                    : (viewport.height - effectiveOffset.dy + 8.0).clamp(
                        12.0,
                        (viewport.height - safeTop).clamp(12.0, double.infinity),
                      );

                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (_showCustomizer)
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () => setState(() => _showCustomizer = false),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    AnimatedPositioned(
                      duration: _dragging
                          ? Duration.zero
                          : const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      left: effectiveOffset.dx,
                      top: effectiveOffset.dy,
                      child: MouseRegion(
                        cursor: canDrag
                            ? (_dragging
                                ? SystemMouseCursors.grabbing
                                : SystemMouseCursors.grab)
                            : SystemMouseCursors.click,
                        onEnter: (_) => setState(() => _hovered = true),
                        onExit: (_) => setState(() => _hovered = false),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _toggleCustomizer,
                          onSecondaryTap: _toggleCustomizer,
                          onPanStart: canDrag
                              ? (_) {
                                  _panStartBase = resolved;
                                  _panMovedDistance = 0.0;
                                }
                              : null,
                          onPanUpdate: canDrag
                              ? (details) {
                                  _panMovedDistance += details.delta.distance;
                                  if (!_dragging &&
                                      _panMovedDistance < _dragActivationSlop) {
                                    return;
                                  }
                                  final cur =
                                      _dragOffset ?? _panStartBase ?? resolved;
                                  final maxX = (viewport.width -
                                          _measuredPillSize.width -
                                          12.0)
                                      .clamp(12.0, double.infinity);
                                  final maxY = (viewport.height -
                                          _measuredPillSize.height -
                                          12.0)
                                      .clamp(5.0, double.infinity);
                                  setState(() {
                                    _dragging = true;
                                    _showCustomizer = false;
                                    _dragOffset = Offset(
                                      (cur.dx + details.delta.dx)
                                          .clamp(12.0, maxX),
                                      (cur.dy + details.delta.dy)
                                          .clamp(5.0, maxY),
                                    );
                                  });
                                }
                              : null,
                          onPanEnd: canDrag
                              ? (_) {
                                  final wasDragging = _dragging;
                                  final finalOffset = _dragOffset ?? resolved;
                                  _panStartBase = null;
                                  _panMovedDistance = 0.0;
                                  if (!wasDragging) {
                                    _toggleCustomizer();
                                    return;
                                  }
                                  var frac = QuotaPillPrefs.offsetToFractions(
                                    offset: finalOffset,
                                    viewport: viewport,
                                    pillSize: _measuredPillSize,
                                  );
                                  if (prefs.moveMode ==
                                      QuotaPillMoveMode.snapEdge) {
                                    frac = QuotaPillPrefs
                                        .snapFractionsToNearestEdge(
                                      xFraction: frac.xFraction,
                                      yFraction: frac.yFraction,
                                    );
                                  }
                                  setState(() {
                                    _dragging = false;
                                    _dragOffset = null;
                                  });
                                  QuotaPillPrefsStore.instance.update(
                                    prefs.copyWith(
                                      xFraction: frac.xFraction,
                                      yFraction: frac.yFraction,
                                      hasCustomPosition: true,
                                    ),
                                  );
                                }
                              : null,
                          onPanCancel: canDrag
                              ? () => setState(() {
                                    _panStartBase = null;
                                    _panMovedDistance = 0.0;
                                    _dragging = false;
                                    _dragOffset = null;
                                  })
                              : null,
                          child: KeyedSubtree(
                            key: _pillKey,
                            child: SubscriptionQuotaPill(
                              hovered: _hovered,
                              dragging: _dragging,
                              showSettingsHint: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_showCustomizer)
                      Positioned(
                        left: panelLeft,
                        top: panelTop,
                        bottom: panelBottom,
                        width: panelWidth,
                        child: TweenAnimationBuilder<double>(
                          tween: Tween<double>(begin: 0.0, end: 1.0),
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOutCubic,
                          builder: (context, anim, child) => Opacity(
                            opacity: anim,
                            child: Transform.scale(
                              scale: 0.96 + 0.04 * anim,
                              alignment: openBelow
                                  ? Alignment.topRight
                                  : Alignment.bottomRight,
                              child: child,
                            ),
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: maxPanelHeight),
                            child: _buildCustomizerCard(context, prefs),
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildCustomizerCard(BuildContext context, QuotaPillPrefs prefs) {
    final tokens = context.tavernTokens;
    final isDark = tokens.isDark;
    return Material(
      type: MaterialType.transparency,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            key: const Key('quota_pill_customizer_panel'),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: isDark ? 0.92 : 0.96),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : tokens.glassBorder.withValues(alpha: 0.8),
                width: 0.9,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.16),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.tune_rounded, size: 16, color: tokens.accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '额度胶囊样式与位置',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        onPressed: _refreshingQuota ? null : _refreshQuota,
                        icon: _refreshingQuota
                            ? SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: tokens.accent,
                                ),
                              )
                            : Icon(Icons.refresh_rounded,
                                size: 16, color: tokens.secondaryText),
                      ),
                      IconButton(
                        key: const Key('quota_pill_reset_btn'),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        onPressed: QuotaPillPrefsStore.instance.reset,
                        icon: Icon(Icons.restart_alt_rounded,
                            size: 16, color: tokens.secondaryText),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        onPressed: () => setState(() => _showCustomizer = false),
                        icon: Icon(Icons.close_rounded,
                            size: 16, color: tokens.secondaryText),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // 1. 胶囊配色（零 Overlay 依赖色卡）
                  Row(
                    children: [
                      Text(
                        '胶囊颜色',
                        style: TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w600,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        _activeColorName(prefs.colorValue),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.accent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: kQuotaPillColorSwatches.map((sw) {
                      final selected = prefs.colorValue == sw.colorValue;
                      final isAuto = sw.colorValue == null;
                      return GestureDetector(
                        key: Key('quota_color_${sw.colorValue ?? 'auto'}'),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          final next = isAuto
                              ? prefs.copyWith(clearColor: true)
                              : prefs.copyWith(colorValue: sw.colorValue);
                          QuotaPillPrefsStore.instance.update(next);
                        },
                        child: Container(
                          width: isAuto ? 54 : 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isAuto
                                ? tokens.accent.withValues(alpha: 0.14)
                                : Color(sw.colorValue!),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: selected
                                  ? tokens.accent
                                  : tokens.glassBorder.withValues(alpha: 0.72),
                              width: selected ? 2.0 : 1.0,
                            ),
                          ),
                          child: isAuto
                              ? Text(
                                  '随主题',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.accent,
                                  ),
                                )
                              : (selected
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 13,
                                      color: Color(sw.colorValue!)
                                                  .computeLuminance() >
                                              0.52
                                          ? const Color(0xFF1F2937)
                                          : Colors.white,
                                    )
                                  : null),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                  // 自定义任意色相彩虹滑条（零 Overlay 依赖，浅色主题柔雾高明度 / 深色主题高级暗琉璃）
                  Builder(
                    builder: (context) {
                      final activeColor = prefs.colorValue != null
                          ? Color(prefs.colorValue!)
                          : tokens.accent;
                      final currentHue = HSLColor.fromColor(activeColor).hue;
                      return _ZeroOverlayTrackSlider(
                        key: const Key('quota_hue_slider'),
                        value: currentHue.clamp(0.0, 360.0),
                        min: 0.0,
                        max: 360.0,
                        trackHeight: 7,
                        thumbColor: Colors.white,
                        thumbBorderColor: tokens.accent,
                        trackGradient: const LinearGradient(
                          colors: [
                            Color(0xFFFCA5A5),
                            Color(0xFFFCD34D),
                            Color(0xFF86EFAC),
                            Color(0xFF7DD3FC),
                            Color(0xFFC4B5FD),
                            Color(0xFFF9A8D4),
                            Color(0xFFFCA5A5),
                          ],
                        ),
                        onChanged: (hue) {
                          final hsl = HSLColor.fromAHSL(
                            1.0,
                            hue,
                            isDark ? 0.42 : 0.65,
                            isDark ? 0.18 : 0.92,
                          );
                          QuotaPillPrefsStore.instance.update(
                            prefs.copyWith(
                              colorValue: hsl.toColor().toARGB32(),
                            ),
                          );
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 6),
                  // 2. 透明度滑块（零 Overlay 依赖）
                  Row(
                    children: [
                      Text(
                        '背景透明度',
                        style: TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w600,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${(prefs.opacity * 100).round()}%',
                        style: TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w700,
                          color: tokens.accent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  _ZeroOverlayTrackSlider(
                    key: const Key('quota_opacity_slider'),
                    value: prefs.opacity,
                    min: 0.18,
                    max: 1.0,
                    trackHeight: 4.5,
                    activeColor: tokens.accent,
                    inactiveColor: tokens.glassBorder.withValues(alpha: 0.45),
                    thumbColor: Colors.white,
                    thumbBorderColor: tokens.accent,
                    onChanged: (v) {
                      QuotaPillPrefsStore.instance.update(
                        prefs.copyWith(opacity: v),
                      );
                    },
                  ),
                  const SizedBox(height: 4),
                  // 3. 移动与定位方式
                  Text(
                    '位置移动方式',
                    style: TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      for (final mode in QuotaPillMoveMode.values)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(
                              right: mode == QuotaPillMoveMode.dockPreset ? 0 : 6,
                            ),
                            child: GestureDetector(
                              key: Key('quota_move_mode_${mode.name}'),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                QuotaPillPrefsStore.instance.update(
                                  prefs.copyWith(moveMode: mode),
                                );
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 6.5),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: prefs.moveMode == mode
                                      ? tokens.accent.withValues(alpha: 0.18)
                                      : tokens.scaffoldBg.withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(
                                    color: prefs.moveMode == mode
                                        ? tokens.accent
                                        : tokens.glassBorder.withValues(alpha: 0.55),
                                    width: prefs.moveMode == mode ? 1.1 : 0.8,
                                  ),
                                ),
                                child: Text(
                                  mode.label,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: prefs.moveMode == mode
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: prefs.moveMode == mode
                                        ? tokens.accent
                                        : tokens.primaryText,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    prefs.moveMode.description,
                    style: TextStyle(
                      fontSize: 11.0,
                      color: tokens.secondaryText,
                    ),
                  ),
                  if (prefs.moveMode == QuotaPillMoveMode.dockPreset) ...[
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: QuotaPillDockAnchor.values.map((anchor) {
                        final selected = prefs.dockAnchor == anchor;
                        return ChoiceChip(
                          key: Key('quota_anchor_${anchor.name}'),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          selected: selected,
                          label: Text(
                            anchor.label,
                            style: const TextStyle(fontSize: 11.2),
                          ),
                          onSelected: (_) {
                            QuotaPillPrefsStore.instance.update(
                              prefs.copyWith(
                                dockAnchor: anchor,
                                hasCustomPosition: false,
                              ),
                            );
                          },
                        );
                      }).toList(),
                    ),
                  ],
                  const SizedBox(height: 8),
                  // 4. 精简与迷你圆点开关
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '精简显示（5h / 周 短标签）',
                          style: TextStyle(
                            fontSize: 11.8,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 26,
                        child: Switch.adaptive(
                          key: const Key('quota_compact_switch'),
                          value: prefs.compact,
                          onChanged: (v) {
                            QuotaPillPrefsStore.instance.update(
                              prefs.copyWith(compact: v, collapsed: false),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '折叠为双色呼吸圆点（极低存在感）',
                          style: TextStyle(
                            fontSize: 11.8,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 26,
                        child: Switch.adaptive(
                          key: const Key('quota_collapse_switch'),
                          value: prefs.collapsed,
                          onChanged: (v) {
                            QuotaPillPrefsStore.instance.update(
                              prefs.copyWith(collapsed: v),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 零 Overlay/OverlayPortal 依赖的轻量滑块（供挂在 MaterialApp.builder 外层的桌面浮层安全使用）
class _ZeroOverlayTrackSlider extends StatelessWidget {
  const _ZeroOverlayTrackSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.trackHeight = 5.0,
    this.activeColor,
    this.inactiveColor,
    this.trackGradient,
    this.thumbColor = Colors.white,
    this.thumbBorderColor = const Color(0xFF94A3B8),
  });

  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final double trackHeight;
  final Color? activeColor;
  final Color? inactiveColor;
  final Gradient? trackGradient;
  final Color thumbColor;
  final Color thumbBorderColor;

  void _updateFromLocalX(double dx, double width) {
    const thumbRadius = 7.5;
    final usable = (width - thumbRadius * 2).clamp(1.0, double.infinity);
    final t = ((dx - thumbRadius) / usable).clamp(0.0, 1.0);
    onChanged(min + (max - min) * t);
  }

  @override
  Widget build(BuildContext context) {
    const thumbRadius = 7.5;
    final span = (max - min).abs() < 1e-6 ? 1.0 : (max - min);
    final frac = ((value - min) / span).clamp(0.0, 1.0);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 240.0;
          final usable = (width - thumbRadius * 2).clamp(1.0, double.infinity);
          final thumbLeft = usable * frac;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _updateFromLocalX(d.localPosition.dx, width),
            onHorizontalDragStart: (d) =>
                _updateFromLocalX(d.localPosition.dx, width),
            onHorizontalDragUpdate: (d) =>
                _updateFromLocalX(d.localPosition.dx, width),
            child: SizedBox(
              height: 26,
              width: width,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Positioned(
                    left: thumbRadius,
                    right: thumbRadius,
                    child: Container(
                      height: trackHeight,
                      decoration: BoxDecoration(
                        color: trackGradient == null
                            ? (inactiveColor ?? Colors.white24)
                            : null,
                        gradient: trackGradient,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  if (trackGradient == null && activeColor != null)
                    Positioned(
                      left: thumbRadius,
                      width: (usable * frac).clamp(0.0, usable),
                      child: Container(
                        height: trackHeight,
                        decoration: BoxDecoration(
                          color: activeColor,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  Positioned(
                    left: thumbLeft,
                    child: Container(
                      width: thumbRadius * 2,
                      height: thumbRadius * 2,
                      decoration: BoxDecoration(
                        color: thumbColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: thumbBorderColor, width: 1.6),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.22),
                            blurRadius: 5,
                            offset: const Offset(0, 1.5),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
