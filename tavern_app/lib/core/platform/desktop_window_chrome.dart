import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../theme/tavern_theme.dart';
import '../../shared/widgets/desktop_studio_fx.dart';
import 'desktop_window_helper.dart';

/// Windows 原生桌面端无边框自定义顶栏高度（彻底替代 Win32 顶部黑色原生系统标题条）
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

class _DesktopWindowChromeShellState
    extends ConsumerState<DesktopWindowChromeShell> {
  bool _fullscreenTopHover = false;

  @override
  Widget build(BuildContext context) {
    if (!isWindowsDesktopApp) return widget.child;

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);

    return ValueListenableBuilder<bool>(
      valueListenable: desktopFullscreenNotifier,
      builder: (context, isFullscreen, _) {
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
                    ),
                  Expanded(child: widget.child),
                ],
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
  });

  final TavernThemeTokens tokens;
  final UiPreferences prefs;
  final VoidCallback? onOpenCommandPalette;
  final ValueChanged<bool>? onAlwaysOnTopChanged;

  @override
  Widget build(BuildContext context) {
    final isDark = tokens.isDark;
    final barStart = Color.lerp(
      tokens.scaffoldBg,
      tokens.accent,
      isDark ? 0.14 : 0.08,
    )!;
    final barMid = Color.lerp(
      tokens.surfaceElevated,
      tokens.secondaryAccent,
      isDark ? 0.10 : 0.06,
    )!;
    final barEnd = Color.lerp(
      tokens.scaffoldBg,
      tokens.secondaryAccent,
      isDark ? 0.14 : 0.08,
    )!;
    final titleColor = tokens.primaryText;
    final mutedColor = tokens.secondaryText;

    return Material(
      key: const Key('desktop_custom_titlebar'),
      color: Colors.transparent,
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: SizedBox(
            height: kDesktopCustomTitleBarHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 主题融合琉璃渐变底衬
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        barStart.withValues(alpha: isDark ? 0.94 : 0.96),
                        barMid.withValues(alpha: isDark ? 0.90 : 0.95),
                        barEnd.withValues(alpha: isDark ? 0.94 : 0.96),
                      ],
                    ),
                  ),
                ),
                // 主体三区内容
                Row(
                  children: [
                    // 1. 左侧品牌徽标与拖拽区
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onPanStart: (_) => startDesktopWindowDragging(),
                      onDoubleTap: toggleDesktopMaximize,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12, right: 10),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: tokens.accent.withValues(alpha: 0.72),
                                  width: 1.1,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color:
                                        tokens.accent.withValues(alpha: 0.28),
                                    blurRadius: 8,
                                  ),
                                ],
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Image.asset(
                                'assets/icons/app_icon_girl.png',
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 13,
                                  color: tokens.accent,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '墨屿酒馆',
                              style: TextStyle(
                                fontSize: 12.8,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                                color: titleColor,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    tokens.accent.withValues(alpha: 0.22),
                                    tokens.secondaryAccent
                                        .withValues(alpha: 0.18),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: tokens.accent.withValues(alpha: 0.42),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                'THEATER STUDIO',
                                style: TextStyle(
                                  fontSize: 9.2,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.7,
                                  color: tokens.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // 2. 中央原生拖拽移动区 + 独立居中星穹命令面板快捷胶囊（胶囊与双击最大化手势分离，点击 0 延迟响应）
                    Expanded(
                      child: LayoutBuilder(
                        builder: (ctx, c) {
                          final showSearchPill = c.maxWidth >= 250;
                          final showThemeTag = c.maxWidth >= 460;
                          return Row(
                            children: [
                              Expanded(
                                child: GestureDetector(
                                  key: const Key('desktop_titlebar_drag_area'),
                                  behavior: HitTestBehavior.opaque,
                                  onPanStart: (_) =>
                                      startDesktopWindowDragging(),
                                  onDoubleTap: toggleDesktopMaximize,
                                  child: const SizedBox.expand(),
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
                              if (showThemeTag) ...[
                                const SizedBox(width: 10),
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onPanStart: (_) =>
                                      startDesktopWindowDragging(),
                                  onDoubleTap: toggleDesktopMaximize,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: tokens.surfaceElevated.withValues(
                                        alpha: isDark ? 0.45 : 0.7,
                                      ),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: tokens.glassBorder
                                            .withValues(alpha: 0.5),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            gradient: LinearGradient(
                                              colors: [
                                                tokens.accent,
                                                tokens.secondaryAccent,
                                              ],
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          prefs.preset.label,
                                          style: TextStyle(
                                            fontSize: 10.8,
                                            fontWeight: FontWeight.w600,
                                            color: mutedColor,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                              Expanded(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onPanStart: (_) =>
                                      startDesktopWindowDragging(),
                                  onDoubleTap: toggleDesktopMaximize,
                                  child: const SizedBox.expand(),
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
                        ValueListenableBuilder<bool>(
                          valueListenable: desktopAlwaysOnTopNotifier,
                          builder: (context, isPinned, _) => _TitleBarIconBtn(
                            key: const Key('desktop_titlebar_pin_btn'),
                            tooltip: isPinned ? '取消窗口置顶' : '窗口置顶（始终位于最前）',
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
                // 底部 1.5px 高定极光流光发丝分割线
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: DesktopAuroraBorderLine(
                    primaryColor: tokens.accent,
                    secondaryColor: tokens.secondaryAccent,
                    height: 1.4,
                    opacity: 0.78,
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
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: _hovered
                ? t.accent.withValues(alpha: t.isDark ? 0.18 : 0.12)
                : t.surfaceElevated.withValues(alpha: t.isDark ? 0.52 : 0.78),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: _hovered
                  ? t.accent.withValues(alpha: 0.65)
                  : t.glassBorder.withValues(alpha: 0.55),
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_rounded,
                size: 13.5,
                color: _hovered ? t.accent : t.secondaryText,
              ),
              const SizedBox(width: 6),
              Text(
                widget.compact ? '星穹速搜' : '搜索角色、世界书或执行指令…',
                style: TextStyle(
                  fontSize: 11.2,
                  fontWeight: FontWeight.w500,
                  color: _hovered ? t.primaryText : t.secondaryText,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: t.scaffoldBg.withValues(alpha: t.isDark ? 0.65 : 0.8),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: t.glassBorder.withValues(alpha: 0.6),
                    width: 0.7,
                  ),
                ),
                child: Text(
                  'Ctrl K',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: t.accent,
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
    required this.accentColor,
    required this.iconColor,
    required this.onTap,
    required this.glyph,
    this.active = false,
    this.isDanger = false,
  });

  final String tooltip;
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

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: widget.isDanger ? 46 : 40,
            height: kDesktopCustomTitleBarHeight - 1.4,
            color: bg,
            alignment: Alignment.center,
            child: CustomPaint(
              size: const Size.square(12),
              painter: _WindowGlyphPainter(
                glyph: widget.glyph,
                color: fg,
                filled: widget.active,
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
        canvas.drawLine(Offset(1.6, 1.6), Offset(w - 1.6, h - 1.6), p);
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
