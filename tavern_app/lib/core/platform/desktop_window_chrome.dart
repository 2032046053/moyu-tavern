import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../theme/tavern_theme.dart';
import '../windows_update.dart';
import 'desktop_window_helper.dart';
import '../../shared/widgets/subscription_quota_pill.dart';

/// Windows 原生桌面端无边框自定义顶栏高度（统一 40px 精致黄金比例，自然融入主题氛围）
const double kDesktopCustomTitleBarHeight = 40.0;

/// Windows 原生桌面端全局无边框沉浸窗口外壳：
/// - 仅在 Windows 原生桌面客户端（`isWindowsDesktopApp`）启用；Web / iPad / Android 端零开销直通 `child`
/// - 非全屏时在窗口最顶部渲染与当前主题色实时联动的 40px 高定琉璃顶栏 + 极光流光底线
/// - 支持原生拖窗、双击最大化、Windows 11 分屏贴靠、📌 窗口置顶、F11 全屏、`Ctrl+K` 星穹命令搜索与最小化/最大化/关闭
/// - F11 全屏时自动收起顶栏，鼠标贴到屏幕最顶缘 6px 时平滑浮现「退出全屏」提示胶囊
class DesktopWindowChromeShell extends ConsumerStatefulWidget {
  const DesktopWindowChromeShell({
    super.key,
    required this.child,
    this.onOpenCommandPalette,
    this.onAlwaysOnTopChanged,
  });

  final Widget child;
  final VoidCallback? onOpenCommandPalette;
  final ValueChanged<bool>? onAlwaysOnTopChanged;

  @override
  ConsumerState<DesktopWindowChromeShell> createState() =>
      _DesktopWindowChromeShellState();
}

class _TitleBarTip {
  const _TitleBarTip({required this.message, required this.rightInset});

  final String message;
  final double rightInset;
}

class _DesktopWindowChromeShellState
    extends ConsumerState<DesktopWindowChromeShell> {
  bool _fullscreenTopHover = false;
  Timer? _tooltipTimer;
  final ValueNotifier<_TitleBarTip?> _tooltipNotifier =
      ValueNotifier<_TitleBarTip?>(null);

  @override
  void dispose() {
    _tooltipTimer?.cancel();
    _tooltipNotifier.dispose();
    super.dispose();
  }

  void _scheduleTitleBarTooltip(String message, double rightInset) {
    _tooltipTimer?.cancel();
    _tooltipTimer = Timer(const Duration(milliseconds: 420), () {
      if (!mounted) return;
      _tooltipNotifier.value = _TitleBarTip(
        message: message,
        rightInset: rightInset,
      );
    });
  }

  void _hideTitleBarTooltip() {
    _tooltipTimer?.cancel();
    if (_tooltipNotifier.value != null) {
      _tooltipNotifier.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isWindowsDesktopApp) return widget.child;

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    // 将当前主题底色同步给 Win32 宿主 WM_PAINT 背景笔刷，拉伸/最大化边缘零黑边闪烁
    unawaited(syncDesktopWindowBackgroundColor(tokens.scaffoldBg));

    return ValueListenableBuilder<bool>(
      valueListenable: desktopFullscreenNotifier,
      builder: (context, isFullscreen, _) {
        if (isFullscreen && _tooltipNotifier.value != null) {
          _tooltipNotifier.value = null;
        }
        return ColoredBox(
          color: tokens.scaffoldBg,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isFullscreen)
                    _DesktopCustomTitleBar(
                      tokens: tokens,
                      prefs: prefs,
                      onOpenCommandPalette: widget.onOpenCommandPalette ??
                          desktopCommandPaletteTrigger,
                      onAlwaysOnTopChanged: widget.onAlwaysOnTopChanged,
                      onShowTooltip: _scheduleTitleBarTooltip,
                      onHideTooltip: _hideTitleBarTooltip,
                    ),
                  Expanded(child: widget.child),
                ],
              ),
              // 顶栏按钮零 Overlay 依赖悬浮提示胶囊（彻底避免 MaterialApp.builder 位于 Navigator 外层时 Material Tooltip 抛出 No Overlay 导致灰块崩溃）
              if (!isFullscreen)
                ValueListenableBuilder<_TitleBarTip?>(
                  valueListenable: _tooltipNotifier,
                  builder: (context, tip, _) {
                    if (tip == null) return const SizedBox.shrink();
                    final isDark = tokens.isDark;
                    return Positioned(
                      top: kDesktopCustomTitleBarHeight + 5,
                      right: tip.rightInset.clamp(8.0, 260.0),
                      child: IgnorePointer(
                        child: Material(
                          type: MaterialType.transparency,
                          child: Container(
                            key: const Key('desktop_titlebar_floating_tooltip'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4.5,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xEE181A29)
                                  : const Color(0xF2272330),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.14),
                                width: 0.7,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.22),
                                  blurRadius: 12,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: Text(
                              tip.message,
                              style: const TextStyle(
                                fontSize: 12.0,
                                fontWeight: FontWeight.w500,
                                color: Colors.white,
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              // 窗口最外圈温润 1px 丝绸内高光描边（非全屏且非最大化时启用，匹配 Win11 8~10px 原生圆角，告别生硬硬框）
              if (!isFullscreen)
                ValueListenableBuilder<bool>(
                  valueListenable: desktopMaximizedNotifier,
                  builder: (context, isMax, _) {
                    if (isMax) return const SizedBox.shrink();
                    final isDark = tokens.isDark;
                    return Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          key: const Key('desktop_soft_window_frame'),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.11)
                                  : Color.lerp(
                                      tokens.accent,
                                      const Color(0xFF475569),
                                      0.68,
                                    )!
                                      .withValues(alpha: 0.16),
                              width: 1.0,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              // F11 真无边框全屏时：顶部 8px 隐形感应热区，鼠标贴顶滑入浮现退出全屏条
              if (isFullscreen)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: MouseRegion(
                    onEnter: (_) => setState(() => _fullscreenTopHover = true),
                    onExit: (_) => setState(() => _fullscreenTopHover = false),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      height: _fullscreenTopHover ? 44 : 8,
                      alignment: Alignment.topCenter,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        opacity: _fullscreenTopHover ? 1.0 : 0.0,
                        child: IgnorePointer(
                          ignoring: !_fullscreenTopHover,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: () => setDesktopFullscreen(false),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.72),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: tokens.accent
                                          .withValues(alpha: 0.65),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.fullscreen_exit_rounded,
                                        size: 15,
                                        color: tokens.accent,
                                      ),
                                      const SizedBox(width: 6),
                                      const Text(
                                        '退出全屏剧场 (F11 / Esc)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // 订阅额度悬浮胶囊条：支持毛玻璃随主题换色、透明度调节、自由拖拽/贴边吸附/固定停靠
              Positioned.fill(
                child: SubscriptionQuotaPillOverlay(
                  isFullscreen: isFullscreen,
                  titleBarHeight: kDesktopCustomTitleBarHeight,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DesktopCustomTitleBar extends StatelessWidget {
  const _DesktopCustomTitleBar({
    required this.tokens,
    required this.prefs,
    required this.onOpenCommandPalette,
    required this.onAlwaysOnTopChanged,
    required this.onShowTooltip,
    required this.onHideTooltip,
  });

  final TavernThemeTokens tokens;
  final UiPreferences prefs;
  final VoidCallback? onOpenCommandPalette;
  final ValueChanged<bool>? onAlwaysOnTopChanged;
  final void Function(String message, double rightInset) onShowTooltip;
  final VoidCallback onHideTooltip;

  @override
  Widget build(BuildContext context) {
    final isDark = tokens.isDark;
    final barStart = Color.lerp(
      tokens.scaffoldBg,
      tokens.surfaceElevated,
      isDark ? 0.55 : 0.72,
    )!;
    final barMid = Color.lerp(
      tokens.surfaceElevated,
      tokens.accent,
      isDark ? 0.05 : 0.035,
    )!;
    final barEnd = Color.lerp(
      tokens.scaffoldBg,
      tokens.secondaryAccent,
      isDark ? 0.06 : 0.035,
    )!;
    final titleColor = tokens.primaryText;
    final mutedColor = tokens.secondaryText;

    return Material(
      key: const Key('desktop_custom_titlebar'),
      color: Colors.transparent,
      child: RepaintBoundary(
        child: SizedBox(
          height: kDesktopCustomTitleBarHeight,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 主题融合柔雾云母渐变底衬（低对比柔和过渡，与下方玻璃舞台浑然一体不割裂）
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      barStart.withValues(alpha: isDark ? 0.94 : 0.96),
                      Color.lerp(barMid, barEnd, 0.45)!
                          .withValues(alpha: isDark ? 0.88 : 0.90),
                    ],
                  ),
                ),
              ),
              // 主体三区内容
              Row(
                children: [
                  // 1. 左侧品牌徽标与 0ms 原生拖拽区
                  _TitleBarDragSurface(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 12, right: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 21,
                            height: 21,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6.5),
                              border: Border.all(
                                color: tokens.accent.withValues(alpha: 0.42),
                                width: 0.8,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: tokens.accent.withValues(alpha: 0.16),
                                  blurRadius: 6,
                                ),
                              ],
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Image.asset(
                              prefs.appIconStyle.previewAsset,
                              fit: BoxFit.cover,
                              cacheWidth: (24 * MediaQuery.devicePixelRatioOf(context)).round(),
                              filterQuality: FilterQuality.medium,
                              errorBuilder: (_, __, ___) => Icon(
                                Icons.auto_awesome_rounded,
                                size: 12.5,
                                color: tokens.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '墨屿酒馆',
                            style: TextStyle(
                              fontSize: 13.2,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.25,
                              color: titleColor,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent.withValues(
                                alpha: isDark ? 0.14 : 0.09,
                              ),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: tokens.accent.withValues(alpha: 0.22),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              'THEATER STUDIO',
                              style: TextStyle(
                                fontSize: 9.8,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.6,
                                color: tokens.accent.withValues(alpha: 0.90),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // 2. 中央宽裕原生 0ms 拖拽移动区 + 独立居中星穹命令面板快捷胶囊
                  Expanded(
                    child: LayoutBuilder(
                      builder: (ctx, c) {
                        final showSearchPill = c.maxWidth >= 250;
                        return Row(
                          children: [
                            const Expanded(
                              child: _TitleBarDragSurface(
                                key: Key('desktop_titlebar_drag_area'),
                                child: SizedBox.expand(),
                              ),
                            ),
                            if (showSearchPill)
                              _TitleBarCommandPill(
                                tokens: tokens,
                                compact: c.maxWidth < 340,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  (onOpenCommandPalette ??
                                          desktopCommandPaletteTrigger)
                                      ?.call();
                                },
                              ),
                            const Expanded(
                              child: _TitleBarDragSurface(
                                child: SizedBox.expand(),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),

                    // 3. 右侧窗口专属功能与原生窗口三键
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _TitleBarUpdatePill(
                          tokens: tokens,
                          onShowTooltip: onShowTooltip,
                          onHideTooltip: onHideTooltip,
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: desktopAlwaysOnTopNotifier,
                          builder: (context, isPinned, _) => _TitleBarIconBtn(
                            key: const Key('desktop_titlebar_pin_btn'),
                            tooltip: isPinned ? '取消窗口置顶' : '窗口置顶（始终位于最前）',
                            tooltipRightInset: 162,
                            onShowTooltip: onShowTooltip,
                            onHideTooltip: onHideTooltip,
                            active: isPinned,
                            accentColor: tokens.accent,
                            iconColor: isPinned ? tokens.accent : mutedColor,
                            onTap: () async {
                              HapticFeedback.selectionClick();
                              final next = await toggleDesktopAlwaysOnTop();
                              onAlwaysOnTopChanged?.call(next);
                            },
                            glyph: _WindowGlyph.pin,
                          ),
                        ),
                        _TitleBarIconBtn(
                          key: const Key('desktop_titlebar_fullscreen_btn'),
                          tooltip: '无边框全屏剧场 (F11)',
                          tooltipRightInset: 124,
                          onShowTooltip: onShowTooltip,
                          onHideTooltip: onHideTooltip,
                          accentColor: tokens.accent,
                          iconColor: mutedColor,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            toggleDesktopFullscreen();
                          },
                          glyph: _WindowGlyph.fullscreen,
                        ),
                        Container(
                          width: 1,
                          height: 15,
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          color: tokens.glassBorder.withValues(alpha: 0.55),
                        ),
                        _TitleBarIconBtn(
                          key: const Key('desktop_titlebar_min_btn'),
                          tooltip: '最小化',
                          tooltipRightInset: 88,
                          onShowTooltip: onShowTooltip,
                          onHideTooltip: onHideTooltip,
                          accentColor: tokens.accent,
                          iconColor: titleColor.withValues(alpha: 0.85),
                          onTap: minimizeDesktopWindow,
                          glyph: _WindowGlyph.minimize,
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: desktopMaximizedNotifier,
                          builder: (context, isMax, _) => _TitleBarIconBtn(
                            key: const Key('desktop_titlebar_max_btn'),
                            tooltip: isMax ? '向下还原' : '最大化',
                            tooltipRightInset: 48,
                            onShowTooltip: onShowTooltip,
                            onHideTooltip: onHideTooltip,
                            accentColor: tokens.accent,
                            iconColor: titleColor.withValues(alpha: 0.85),
                            onTap: toggleDesktopMaximize,
                            glyph: isMax
                                ? _WindowGlyph.restore
                                : _WindowGlyph.maximize,
                          ),
                        ),
                        _TitleBarIconBtn(
                          key: const Key('desktop_titlebar_close_btn'),
                          tooltip: '关闭',
                          tooltipRightInset: 10,
                          onShowTooltip: onShowTooltip,
                          onHideTooltip: onHideTooltip,
                          accentColor: const Color(0xFFE81123),
                          iconColor: titleColor.withValues(alpha: 0.88),
                          isDanger: true,
                          onTap: closeDesktopWindow,
                          glyph: _WindowGlyph.close,
                        ),
                      ],
                    ),
                  ],
                ),
              // 底部极柔 0.8px 淡雅呼吸渐隐细丝（两端自然消融，彻底告别生硬“一刀切”横线）
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 0.8,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.transparent,
                          tokens.accent.withValues(alpha: isDark ? 0.24 : 0.16),
                          tokens.secondaryAccent
                              .withValues(alpha: isDark ? 0.22 : 0.14),
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.22, 0.78, 1.0],
                      ),
                    ),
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

/// 顶栏 0ms 原生跟手拖拽热区：
/// - 绕过 GestureDetector 的 18px 拖动手势阈值与双击竞技场延迟
/// - 鼠标左键按下瞬间立即唤起 Win32 原生拖窗；320ms 内同位连击触发双击最大化/还原
class _TitleBarDragSurface extends StatefulWidget {
  const _TitleBarDragSurface({super.key, required this.child});

  final Widget child;

  @override
  State<_TitleBarDragSurface> createState() => _TitleBarDragSurfaceState();
}

class _TitleBarDragSurfaceState extends State<_TitleBarDragSurface> {
  DateTime? _lastPrimaryDownAt;
  Offset? _lastPrimaryDownPos;

  void _handlePointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryMouseButton) return;
    final now = DateTime.now();
    final prevAt = _lastPrimaryDownAt;
    final prevPos = _lastPrimaryDownPos;
    if (prevAt != null &&
        prevPos != null &&
        now.difference(prevAt).inMilliseconds <= 320 &&
        (event.position - prevPos).distance <= 6.0) {
      _lastPrimaryDownAt = null;
      _lastPrimaryDownPos = null;
      toggleDesktopMaximize();
      return;
    }
    _lastPrimaryDownAt = now;
    _lastPrimaryDownPos = event.position;
    startDesktopWindowDragging();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      child: widget.child,
    );
  }
}

class _TitleBarCommandPill extends StatefulWidget {
  const _TitleBarCommandPill({
    required this.tokens,
    required this.compact,
    required this.onTap,
  });

  final TavernThemeTokens tokens;
  final bool compact;
  final VoidCallback onTap;

  @override
  State<_TitleBarCommandPill> createState() => _TitleBarCommandPillState();
}

class _TitleBarCommandPillState extends State<_TitleBarCommandPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: const Key('desktop_titlebar_command_btn'),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 11.5),
          decoration: BoxDecoration(
            color: _hovered
                ? t.accent.withValues(alpha: t.isDark ? 0.14 : 0.09)
                : t.surfaceElevated.withValues(alpha: t.isDark ? 0.44 : 0.68),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: _hovered
                  ? t.accent.withValues(alpha: 0.42)
                  : (t.isDark
                      ? Colors.white.withValues(alpha: 0.10)
                      : t.glassBorder.withValues(alpha: 0.45)),
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_rounded,
                size: 13.5,
                color: _hovered ? t.accent : t.secondaryText.withValues(alpha: 0.85),
              ),
              const SizedBox(width: 6),
              Text(
                widget.compact ? '星穹速搜' : '搜索角色、世界书或执行指令…',
                style: TextStyle(
                  fontSize: 12.0,
                  fontWeight: FontWeight.w400,
                  letterSpacing: 0.1,
                  color: _hovered ? t.primaryText : t.secondaryText,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: t.scaffoldBg.withValues(alpha: t.isDark ? 0.55 : 0.72),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: t.glassBorder.withValues(alpha: 0.42),
                    width: 0.65,
                  ),
                ),
                child: Text(
                  'Ctrl K',
                  style: TextStyle(
                    fontSize: 10.2,
                    fontWeight: FontWeight.w600,
                    color: t.accent.withValues(alpha: 0.90),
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

enum _WindowGlyph { pin, fullscreen, minimize, maximize, restore, close }

class _TitleBarIconBtn extends StatefulWidget {
  const _TitleBarIconBtn({
    super.key,
    required this.tooltip,
    required this.tooltipRightInset,
    required this.onShowTooltip,
    required this.onHideTooltip,
    required this.accentColor,
    required this.iconColor,
    required this.onTap,
    required this.glyph,
    this.active = false,
    this.isDanger = false,
  });

  final String tooltip;
  final double tooltipRightInset;
  final void Function(String message, double rightInset) onShowTooltip;
  final VoidCallback onHideTooltip;
  final Color accentColor;
  final Color iconColor;
  final VoidCallback onTap;
  final _WindowGlyph glyph;
  final bool active;
  final bool isDanger;

  @override
  State<_TitleBarIconBtn> createState() => _TitleBarIconBtnState();
}

class _TitleBarIconBtnState extends State<_TitleBarIconBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = _hovered
        ? (widget.isDanger
            ? const Color(0xFFE81123)
            : widget.accentColor.withValues(alpha: 0.16))
        : (widget.active
            ? widget.accentColor.withValues(alpha: 0.14)
            : Colors.transparent);
    final fg = _hovered && widget.isDanger ? Colors.white : widget.iconColor;

    return Semantics(
      label: widget.tooltip,
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          setState(() => _hovered = true);
          widget.onShowTooltip(widget.tooltip, widget.tooltipRightInset);
        },
        onExit: (_) {
          setState(() => _hovered = false);
          widget.onHideTooltip();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            widget.onHideTooltip();
            widget.onTap();
          },
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.isDanger ? 3 : 2,
              vertical: 3,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 130),
              width: widget.isDanger ? 42 : 36,
              height: kDesktopCustomTitleBarHeight - 6,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: CustomPaint(
                size: const Size.square(11),
                painter: _WindowGlyphPainter(
                  glyph: widget.glyph,
                  color: fg,
                  filled: widget.active,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowGlyphPainter extends CustomPainter {
  const _WindowGlyphPainter({
    required this.glyph,
    required this.color,
    this.filled = false,
  });

  final _WindowGlyph glyph;
  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final w = size.width;
    final h = size.height;

    switch (glyph) {
      case _WindowGlyph.minimize:
        canvas.drawLine(Offset(1, h * 0.56), Offset(w - 1, h * 0.56), p);
      case _WindowGlyph.maximize:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(1.2, 1.2, w - 2.4, h - 2.4),
            const Radius.circular(1.6),
          ),
          p,
        );
      case _WindowGlyph.restore:
        final front = RRect.fromRectAndRadius(
          Rect.fromLTWH(1.0, 3.2, w - 4.2, h - 4.2),
          const Radius.circular(1.4),
        );
        canvas.drawRRect(front, p);
        final back = Path()
          ..moveTo(3.4, 3.2)
          ..lineTo(3.4, 1.2)
          ..lineTo(w - 1.2, 1.2)
          ..lineTo(w - 1.2, h - 3.4)
          ..lineTo(w - 3.2, h - 3.4);
        canvas.drawPath(back, p);
      case _WindowGlyph.close:
        canvas.drawLine(const Offset(1.6, 1.6), Offset(w - 1.6, h - 1.6), p);
        canvas.drawLine(Offset(w - 1.6, 1.6), Offset(1.6, h - 1.6), p);
      case _WindowGlyph.fullscreen:
        const seg = 3.2;
        canvas.drawPath(
          Path()
            ..moveTo(1, 1 + seg)
            ..lineTo(1, 1)
            ..lineTo(1 + seg, 1)
            ..moveTo(w - 1 - seg, 1)
            ..lineTo(w - 1, 1)
            ..lineTo(w - 1, 1 + seg)
            ..moveTo(1, h - 1 - seg)
            ..lineTo(1, h - 1)
            ..lineTo(1 + seg, h - 1)
            ..moveTo(w - 1 - seg, h - 1)
            ..lineTo(w - 1, h - 1)
            ..lineTo(w - 1, h - 1 - seg),
          p,
        );
      case _WindowGlyph.pin:
        final head = Path()
          ..moveTo(w * 0.34, 1.4)
          ..lineTo(w * 0.66, 1.4)
          ..lineTo(w * 0.62, h * 0.48)
          ..lineTo(w * 0.80, h * 0.62)
          ..lineTo(w * 0.20, h * 0.62)
          ..lineTo(w * 0.38, h * 0.48)
          ..close();
        if (filled) {
          canvas.drawPath(
            head,
            Paint()
              ..color = color.withValues(alpha: 0.32)
              ..style = PaintingStyle.fill,
          );
        }
        canvas.drawPath(head, p);
        canvas.drawLine(Offset(w * 0.5, h * 0.62), Offset(w * 0.5, h - 1.0), p);
    }
  }

  @override
  bool shouldRepaint(covariant _WindowGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.filled != filled;
}

/// 顶栏内嵌零遮挡桌面端更新进度胶囊（仅在下载、校验、断点暂停或安装就绪时显现，平时 0 占位）
class _TitleBarUpdatePill extends StatefulWidget {
  const _TitleBarUpdatePill({
    required this.tokens,
    required this.onShowTooltip,
    required this.onHideTooltip,
  });

  final TavernThemeTokens tokens;
  final void Function(String message, double rightInset) onShowTooltip;
  final VoidCallback onHideTooltip;

  @override
  State<_TitleBarUpdatePill> createState() => _TitleBarUpdatePillState();
}

class _TitleBarUpdatePillState extends State<_TitleBarUpdatePill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<WindowsUpdateProgress>(
      valueListenable: windowsUpdateProgress,
      builder: (context, progress, _) {
        final isReady = progress.stage == WindowsUpdateStage.readyToInstall;
        final isTransfer = progress.isActiveTransfer;
        final isPausedResume = progress.stage == WindowsUpdateStage.failed &&
            progress.resumable &&
            progress.release != null;
        if (!isReady && !isTransfer && !isPausedResume) {
          return const SizedBox.shrink();
        }

        final pct = progress.percentInt;
        final buildNum = progress.release?.build ?? 0;
        final Color tone;
        final String label;
        final String tip;
        final VoidCallback onTap;

        if (isReady) {
          tone = const Color(0xFF10B981);
          label = '安装 #$buildNum';
          tip = '桌面端 Build #$buildNum 已校验就绪，点击立即静默升级';
          onTap = () => unawaited(promptInstallDownloadedWindowsUpdate());
        } else if (progress.stage == WindowsUpdateStage.verifying) {
          tone = widget.tokens.accent;
          label = '校验中';
          tip = '正在校验桌面端 Build #$buildNum 安装包 SHA-256 完整性…';
          onTap = () => unawaited(showWindowsDownloadProgressDialog());
        } else if (isPausedResume) {
          tone = const Color(0xFFF59E0B);
          label = pct != null ? '续传 $pct%' : '继续更新';
          tip = '${progress.summary}（点击继续断点续传）';
          onTap = () {
            final rel = progress.release;
            if (rel != null) {
              unawaited(startWindowsBackgroundDownload(rel));
            }
          };
        } else {
          tone = widget.tokens.accent;
          label = progress.stage == WindowsUpdateStage.retrying
              ? '重连中'
              : (pct != null ? '$pct%' : '更新中');
          tip = '${progress.summary}（点击查看详情或暂停）';
          onTap = () => unawaited(showWindowsDownloadProgressDialog());
        }

        return Padding(
          padding: const EdgeInsets.only(right: 6),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) {
              setState(() => _hover = true);
              widget.onShowTooltip(tip, 200);
            },
            onExit: (_) {
              setState(() => _hover = false);
              widget.onHideTooltip();
            },
            child: GestureDetector(
              key: const Key('desktop_titlebar_update_pill'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                widget.onHideTooltip();
                HapticFeedback.selectionClick();
                onTap();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                height: 24,
                padding: const EdgeInsets.symmetric(horizontal: 8.5),
                decoration: BoxDecoration(
                  color: tone.withValues(
                    alpha: _hover
                        ? (widget.tokens.isDark ? 0.30 : 0.22)
                        : (widget.tokens.isDark ? 0.20 : 0.14),
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: tone.withValues(alpha: _hover ? 0.72 : 0.46),
                    width: 0.9,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isTransfer)
                      SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          value: progress.stage == WindowsUpdateStage.downloading
                              ? progress.fraction
                              : null,
                          color: tone,
                        ),
                      )
                    else
                      Icon(
                        isReady
                            ? Icons.system_update_alt_rounded
                            : Icons.play_arrow_rounded,
                        size: 13,
                        color: tone,
                      ),
                    const SizedBox(width: 4.5),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.2,
                        fontWeight: FontWeight.w700,
                        color: widget.tokens.isDark
                            ? Colors.white.withValues(alpha: 0.94)
                            : tone,
                        decoration: TextDecoration.none,
                        height: 1.05,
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
}
