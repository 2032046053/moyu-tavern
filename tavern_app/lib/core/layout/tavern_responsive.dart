import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../platform/desktop_window_helper.dart';
import '../platform/desktop_workspace_prefs.dart';
import '../platform/web_env_helper.dart';
import '../theme/tavern_theme.dart';
import '../../shared/widgets/desktop_studio_fx.dart';
import '../../shared/widgets/tavern_portrait_image.dart';
import '../../shared/widgets/theme_ambient_effects.dart';
import 'tavern_adaptive_metrics.dart';

export 'tavern_adaptive_metrics.dart';

/// 墨屿酒馆三档自适应布局断点（手机 / 平板竖屏与分屏 / 平板横屏与桌面剧场）
/// - 宽度 < 600（phone）：手机端全宽单列布局与贴底弹窗
/// - 600 <= 宽度 < 960（tablet）：iPad / 安卓平板竖屏与分屏专属布局（2 列精装海报网格、居中黄金阅读列、受限宽度抽屉、居中弹窗）
/// - 宽度 >= 960（desktop）：iPad / 安卓平板横屏与电脑桌面端剧场版（960~1179 为紧凑横屏平板模式，自动折叠左翼轨防挤压；>= 1180 完整展开；>= 1320 超宽三栏常驻）
const double kTabletTavernBreakpoint = 600.0;
const double kDesktopTavernBreakpoint = 960.0;
const double kDesktopTier1024 = 1024.0;
const double kCompactDesktopBreakpoint = 1180.0;
const double kDesktopTier1280 = 1280.0;
const double kUltraWideDesktopBreakpoint = 1320.0;
const double kDesktopTier1440 = 1440.0;
const double kDesktopTier1920 = 1920.0;

/// 四档桌面端渐进最大工作台宽度（1024 / 1280 / 1440 / 1920+）
double desktopProgressiveMaxWidth(double viewportWidth, {double requested = 1160}) {
  if (viewportWidth < kDesktopTier1280) {
    return math.min(requested, math.max(820.0, viewportWidth - 32.0));
  }
  if (viewportWidth < kDesktopTier1440) {
    return math.min(math.max(requested, 1180.0), 1240.0);
  }
  if (viewportWidth < kDesktopTier1920) {
    return math.min(math.max(requested, 1280.0), 1360.0);
  }
  return math.min(math.max(requested, 1440.0), 1560.0);
}

/// 四档桌面端外边距令牌
double desktopOuterMargin(double viewportWidth) {
  if (viewportWidth < kDesktopTier1280) return 16.0;
  if (viewportWidth < kDesktopTier1440) return 20.0;
  if (viewportWidth < kDesktopTier1920) return 24.0;
  return 28.0;
}

/// 四档桌面端粒子密度预算（1024/1280/1440/1920+ -> 0/6/10/16）
int desktopParticleBudget(double viewportWidth) {
  if (viewportWidth < kDesktopTier1024) return 0;
  if (viewportWidth < kDesktopTier1280) return 6;
  if (viewportWidth < kDesktopTier1440) return 10;
  return 16;
}

enum TavernLayoutClass { phone, tablet, desktop }

/// 获取当前视口所属的三档设备布局形态
/// 注：Windows 原生桌面端最小窗口宽 800px，在 760~959px 窄窗区间保持桌面壳层连续适配，
/// 绝不在拖拽缩窄经过 960px 时暴力销毁整个桌面树/MP4 播放器并切到手机布局。
TavernLayoutClass tavernLayoutClassOf(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  final desktopMin = isWindowsDesktopApp ? 760.0 : kDesktopTavernBreakpoint;
  if (w >= desktopMin) return TavernLayoutClass.desktop;
  if (w >= kTabletTavernBreakpoint) return TavernLayoutClass.tablet;
  return TavernLayoutClass.phone;
}

/// 判断当前是否处于平板竖屏 / 分屏专属区间（600 <= width < 960）
bool isTabletTavernLayout(BuildContext context) {
  if (isWindowsDesktopApp) return false;
  final w = MediaQuery.sizeOf(context).width;
  return w >= kTabletTavernBreakpoint && w < kDesktopTavernBreakpoint;
}

/// 判断当前是否为平板及以上大屏（width >= 600，含竖屏/横屏平板与桌面端）
bool isTabletOrDesktopLayout(BuildContext context) {
  return MediaQuery.sizeOf(context).width >= kTabletTavernBreakpoint;
}

/// 判断当前窗口是否应启用桌面/横屏平板剧场布局（Web/平板 >= 960px；Windows 原生客户端 >= 760px 保持连续不断裂）
bool isDesktopTavernLayout(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  return w >= (isWindowsDesktopApp ? 760.0 : kDesktopTavernBreakpoint);
}

/// 判断当前是否为紧凑桌面/横屏平板区间（Web/平板 960~1179；Windows 原生 760~1179）
bool isCompactDesktopLayout(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  final desktopMin = isWindowsDesktopApp ? 760.0 : kDesktopTavernBreakpoint;
  return w >= desktopMin && w < kCompactDesktopBreakpoint;
}

/// 判断当前窗口是否属于超宽屏桌面（>= 1320px）
bool isUltraWideTavernDesktop(BuildContext context) {
  return MediaQuery.sizeOf(context).width >= kUltraWideDesktopBreakpoint;
}

/// 平板竖屏居中黄金列宽约束容器：
/// - 手机（< 600）：透传子组件，保持 100% 原始边缘与全宽
/// - 平板竖屏 / 分屏（600~959）：使用 LayoutBuilder 计算居中黄金列宽并保持垂直完整约束，
///   确保内部的 Column / Expanded / TabBarView / ListView 均稳定获得确定尺寸而不塌陷或拉扁
class TavernTabletContentConstraint extends StatelessWidget {
  const TavernTabletContentConstraint({
    super.key,
    required this.child,
    this.maxWidth = 740,
    this.horizontalPadding = 20,
  });

  final Widget child;
  final double maxWidth;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    if (!isTabletTavernLayout(context)) return child;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availW = constraints.maxWidth.isFinite
            ? math.max(0.0, constraints.maxWidth - horizontalPadding * 2)
            : maxWidth;
        final targetW = math.min(maxWidth, availW);
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: targetW,
            height: constraints.maxHeight.isFinite
                ? constraints.maxHeight
                : null,
            child: child,
          ),
        );
      },
    );
  }
}

/// 测试期可强制开启手机网页护航模式，用于验证微信/移动浏览器防 OOM 逻辑
bool? debugForceMobileWebMode;

/// 判断当前是否运行在「真移动终端网页端 / 内置 WebView」（内存与 WebGL 显存受限环境）
/// - 电脑桌面浏览器（非移动 UA 且非受限 WebView）即使手动缩窄窗口到 < 960px 切单列布局，
///   依然保有桌面级 GPU 与大内存，绝不误杀自建 MP4 动态立绘播放、毛玻璃与 2K 画质；
/// - 原生 Android App（!kIsWeb）返回 false，保留原生硬件加速与满血画质。
bool isMobileWebViewport(BuildContext context) {
  if (debugForceMobileWebMode != null) return debugForceMobileWebMode!;
  if (!kIsWeb) return false;
  return isMobileUserAgent || isConstrainedInAppWebView;
}

/// 判断当前界面是否安全允许挂载原生 `<video>` HtmlElementView
/// - 原生 Android App / 电脑桌面网页：全部放行
/// - 微信 XWeb / QQ / 微博内置 WebView：禁止挂载 `<video>` HtmlElementView（避免 CanvasKit 双 WebGL 表面分裂导致渲染进程崩溃，自动走高清静态封面 + 2.5D 微呼吸 + 粒子特效）
/// - 手机系统浏览器（Chrome / Safari）：仅放行全屏主舞台单个轻流视频，列表卡片与头像保持高清静态封面防并发解码器 OOM
bool isSafeForInlineWebVideo(
  BuildContext context, {
  bool isPrimaryStage = false,
}) {
  if (!isMobileWebViewport(context)) return true;
  if (isConstrainedInAppWebView) return false;
  return isPrimaryStage;
}

/// 全屏背景/立绘推荐解码像素宽度：
/// - 手机网页端收敛至 768~960px（2.2× 手机视网膜清晰度，单图内存由 14.7MB 骤降至 ~2.5MB）
/// - iPad / 安卓平板系统浏览器提供 1600~2048px Retina 高清画质（受限 WebView 仍走防 OOM 档）
/// - 电脑桌面端与原生 App 保持 1280~2560px 真 2K 满血画质
int recommendedBackdropDecodeWidth(
  BuildContext context, {
  int desktopMin = 1280,
  int desktopMax = 2560,
}) {
  if (isMobileWebViewport(context)) {
    return isConstrainedInAppWebView ? 768 : 960;
  }
  final mq = MediaQuery.maybeOf(context);
  if (kIsWeb && isTabletUserAgent && !isConstrainedInAppWebView) {
    if (mq == null) return 1920;
    return (mq.size.width * mq.devicePixelRatio)
        .round()
        .clamp(1440, 2048);
  }
  if (mq == null) return desktopMax;
  return (mq.size.width * mq.devicePixelRatio)
      .round()
      .clamp(desktopMin, desktopMax);
}

/// 书架卡片 / 装扮列表卡片推荐解码像素宽度（杜绝手机网页在 360px 卡片里硬解 1920px 大图，平板 Retina 保持清晰）
int recommendedCardDecodeWidth(
  BuildContext context, {
  int desktopWidth = 1080,
}) {
  if (isMobileWebViewport(context)) {
    return isConstrainedInAppWebView ? 420 : 540;
  }
  if (kIsWeb && isTabletUserAgent && !isConstrainedInAppWebView) {
    return desktopWidth.clamp(680, 900);
  }
  return desktopWidth;
}

/// 桌面端 / 平板端 / 手机端自适应弹窗容器：
/// - 手机端（< 600）：保持原生贴底抽屉 `showModalBottomSheet`
/// - 平板端与桌面端（>= 600）：弹出优雅居中的悬浮琉璃对话框，彻底告别平板/宽屏横贯底部的拉宽底栏
Future<T?> showTavernAdaptiveModal<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double desktopMaxWidth = 540,
  double desktopMaxHeightFactor = 0.86,
}) {
  if (!isTabletOrDesktopLayout(context)) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: builder,
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: Colors.black.withOpacityCompat(0.46),
    builder: (dialogCtx) {
      final metrics = TavernAdaptiveMetrics.of(dialogCtx);
      final sz = metrics.viewportSize;
      final isTablet = sz.width < kDesktopTavernBreakpoint;
      final insetPadding = metrics.modalInsetPadding();
      final modalBox = metrics.modalConstraints(
        preferredMaxWidth: desktopMaxWidth,
        preferredMaxHeight:
            math.max(220.0, metrics.availableHeight * desktopMaxHeightFactor),
        horizontalMargin: isTablet ? 44.0 : insetPadding.horizontal,
        verticalMargin: insetPadding.vertical,
      );
      return Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: insetPadding,
        child: ConstrainedBox(
          constraints: modalBox,
          child: builder(dialogCtx),
        ),
      );
    },
  );
}

/// 零字体依赖的桌面高定线性矢量图标枚举（彻底杜绝 Web `--tree-shake-icons` 或旧浏览器字体缓存导致图标隐形）
enum TavernVectorGlyph {
  hall,
  companion,
  worldbook,
  garb,
  workshop,
  preset,
  wallet,
  modelHub,
  settings,
  guide,
  community,
  back,
  shield,
  logout,
  volumeOff,
  volumeUp,
  effectsSpark,
  themeStars,
  arrowForward,
  download,
  fullscreen,
}

/// 墨屿酒馆自绘高分屏矢量线性图标组件（纯 Canvas Path 绘制，发丝级锐利且 100% 永不丢字形）
class TavernVectorIcon extends StatelessWidget {
  const TavernVectorIcon(
    this.glyph, {
    super.key,
    this.size = 19,
    this.color,
    this.strokeWidth,
  });

  final TavernVectorGlyph glyph;
  final double size;
  final Color? color;
  final double? strokeWidth;

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        color ?? IconTheme.of(context).color ?? context.tavernTokens.primaryText;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        size: Size.square(size),
        painter: _TavernVectorIconPainter(
          glyph: glyph,
          color: resolvedColor,
          strokeWidth: strokeWidth ?? (size * 0.092).clamp(1.45, 2.2),
        ),
      ),
    );
  }
}

class _TavernVectorIconPainter extends CustomPainter {
  const _TavernVectorIconPainter({
    required this.glyph,
    required this.color,
    required this.strokeWidth,
  });

  final TavernVectorGlyph glyph;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    switch (glyph) {
      case TavernVectorGlyph.hall:
        // 精致高脚鸡尾酒杯 + 右上轻樱签
        final cup = Path()
          ..moveTo(w * 0.18, h * 0.22)
          ..lineTo(w * 0.82, h * 0.22)
          ..lineTo(w * 0.50, h * 0.56)
          ..close();
        canvas.drawPath(cup, stroke);
        canvas.drawLine(
          Offset(w * 0.30, h * 0.34),
          Offset(w * 0.70, h * 0.34),
          stroke..strokeWidth = strokeWidth * 0.85,
        );
        stroke.strokeWidth = strokeWidth;
        canvas.drawLine(
          Offset(w * 0.50, h * 0.56),
          Offset(w * 0.50, h * 0.84),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.32, h * 0.84),
          Offset(w * 0.68, h * 0.84),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.62, h * 0.30),
          Offset(w * 0.78, h * 0.12),
          stroke,
        );
        break;

      case TavernVectorGlyph.companion:
        // 精致圆润聊天泡 + 中心小心形（伴侣好友日常）
        final bubble = Path()
          ..moveTo(w * 0.24, h * 0.18)
          ..lineTo(w * 0.76, h * 0.18)
          ..quadraticBezierTo(w * 0.88, h * 0.18, w * 0.88, h * 0.30)
          ..lineTo(w * 0.88, h * 0.60)
          ..quadraticBezierTo(w * 0.88, h * 0.72, w * 0.76, h * 0.72)
          ..lineTo(w * 0.42, h * 0.72)
          ..lineTo(w * 0.22, h * 0.84)
          ..lineTo(w * 0.25, h * 0.72)
          ..quadraticBezierTo(w * 0.12, h * 0.71, w * 0.12, h * 0.60)
          ..lineTo(w * 0.12, h * 0.30)
          ..quadraticBezierTo(w * 0.12, h * 0.18, w * 0.24, h * 0.18)
          ..close();
        canvas.drawPath(bubble, stroke);
        final heart = Path()
          ..moveTo(w * 0.50, h * 0.59)
          ..cubicTo(w * 0.34, h * 0.49, w * 0.31, h * 0.36, w * 0.41, h * 0.33)
          ..cubicTo(w * 0.46, h * 0.32, w * 0.49, h * 0.35, w * 0.50, h * 0.38)
          ..cubicTo(w * 0.51, h * 0.35, w * 0.54, h * 0.32, w * 0.59, h * 0.33)
          ..cubicTo(w * 0.69, h * 0.36, w * 0.66, h * 0.49, w * 0.50, h * 0.59)
          ..close();
        canvas.drawPath(heart, fill);
        break;

      case TavernVectorGlyph.worldbook:
        // 翻开的精装书卷
        final leftPage = Path()
          ..moveTo(w * 0.50, h * 0.28)
          ..quadraticBezierTo(w * 0.32, h * 0.18, w * 0.13, h * 0.24)
          ..lineTo(w * 0.13, h * 0.77)
          ..quadraticBezierTo(w * 0.32, h * 0.72, w * 0.50, h * 0.82);
        final rightPage = Path()
          ..moveTo(w * 0.50, h * 0.28)
          ..quadraticBezierTo(w * 0.68, h * 0.18, w * 0.87, h * 0.24)
          ..lineTo(w * 0.87, h * 0.77)
          ..quadraticBezierTo(w * 0.68, h * 0.72, w * 0.50, h * 0.82);
        canvas.drawPath(leftPage, stroke);
        canvas.drawPath(rightPage, stroke);
        canvas.drawLine(
          Offset(w * 0.50, h * 0.28),
          Offset(w * 0.50, h * 0.82),
          stroke,
        );
        break;

      case TavernVectorGlyph.garb:
        // 星芒菱钻（个性装扮工坊）
        final mainStar = Path()
          ..moveTo(w * 0.44, h * 0.14)
          ..quadraticBezierTo(w * 0.48, h * 0.44, w * 0.78, h * 0.48)
          ..quadraticBezierTo(w * 0.48, h * 0.52, w * 0.44, h * 0.82)
          ..quadraticBezierTo(w * 0.40, h * 0.52, w * 0.10, h * 0.48)
          ..quadraticBezierTo(w * 0.40, h * 0.44, w * 0.44, h * 0.14)
          ..close();
        canvas.drawPath(mainStar, stroke);
        // 右上副星芒
        canvas.drawLine(
          Offset(w * 0.78, h * 0.16),
          Offset(w * 0.78, h * 0.30),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.71, h * 0.23),
          Offset(w * 0.85, h * 0.23),
          stroke,
        );
        canvas.drawCircle(Offset(w * 0.76, h * 0.76), w * 0.055, fill);
        break;

      case TavernVectorGlyph.workshop:
        // 魔法星杖（角色工坊）
        canvas.drawLine(
          Offset(w * 0.16, h * 0.84),
          Offset(w * 0.64, h * 0.36),
          stroke,
        );
        // 杖端星芒
        canvas.drawLine(
          Offset(w * 0.72, h * 0.14),
          Offset(w * 0.72, h * 0.36),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.61, h * 0.25),
          Offset(w * 0.83, h * 0.25),
          stroke,
        );
        canvas.drawCircle(Offset(w * 0.36, h * 0.28), w * 0.05, fill);
        canvas.drawCircle(Offset(w * 0.80, h * 0.56), w * 0.05, fill);
        break;

      case TavernVectorGlyph.preset:
        // 三行精密调音滑块（提示词预设）
        final ys = [h * 0.26, h * 0.50, h * 0.74];
        final xs = [w * 0.36, w * 0.68, w * 0.44];
        for (var i = 0; i < 3; i++) {
          final y = ys[i];
          final cx = xs[i];
          final r = w * 0.095;
          canvas.drawLine(
            Offset(w * 0.14, y),
            Offset((cx - r).clamp(w * 0.14, w * 0.86), y),
            stroke,
          );
          canvas.drawLine(
            Offset((cx + r).clamp(w * 0.14, w * 0.86), y),
            Offset(w * 0.86, y),
            stroke,
          );
          canvas.drawCircle(Offset(cx, y), r, stroke);
        }
        break;

      case TavernVectorGlyph.wallet:
        // 圆角琉璃钱包 + 侧边卡扣
        final body = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.13, h * 0.26, w * 0.74, h * 0.54),
          Radius.circular(w * 0.14),
        );
        canvas.drawRRect(body, stroke);
        final topFlap = Path()
          ..moveTo(w * 0.20, h * 0.26)
          ..lineTo(w * 0.24, h * 0.17)
          ..quadraticBezierTo(w * 0.26, h * 0.14, w * 0.31, h * 0.14)
          ..lineTo(w * 0.72, h * 0.14)
          ..quadraticBezierTo(w * 0.77, h * 0.14, w * 0.78, h * 0.20)
          ..lineTo(w * 0.79, h * 0.26);
        canvas.drawPath(topFlap, stroke);
        final clasp = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.58, h * 0.44, w * 0.29, h * 0.18),
          Radius.circular(w * 0.09),
        );
        canvas.drawRRect(clasp, stroke);
        canvas.drawCircle(Offset(w * 0.69, h * 0.53), w * 0.042, fill);
        break;

      case TavernVectorGlyph.settings:
        // 8 齿精密机械齿轮 + 内心圆环（外观与设置，彻底根治图标隐形）
        final cx = w * 0.50;
        final cy = h * 0.50;
        final outerR = w * 0.41;
        final innerR = w * 0.285;
        const teeth = 8;
        final gear = Path();
        for (var i = 0; i < teeth; i++) {
          final baseAngle = (i * 2 * math.pi) / teeth - math.pi / 2;
          const step = (2 * math.pi) / teeth;
          final a0 = baseAngle - step * 0.28;
          final a1 = baseAngle - step * 0.16;
          final a2 = baseAngle + step * 0.16;
          final a3 = baseAngle + step * 0.28;
          final p0 = Offset(cx + innerR * math.cos(a0), cy + innerR * math.sin(a0));
          final p1 = Offset(cx + outerR * math.cos(a1), cy + outerR * math.sin(a1));
          final p2 = Offset(cx + outerR * math.cos(a2), cy + outerR * math.sin(a2));
          final p3 = Offset(cx + innerR * math.cos(a3), cy + innerR * math.sin(a3));
          if (i == 0) {
            gear.moveTo(p0.dx, p0.dy);
          } else {
            gear.lineTo(p0.dx, p0.dy);
          }
          gear
            ..lineTo(p1.dx, p1.dy)
            ..lineTo(p2.dx, p2.dy)
            ..lineTo(p3.dx, p3.dy);
        }
        gear.close();
        canvas.drawPath(gear, stroke);
        canvas.drawCircle(Offset(cx, cy), w * 0.145, stroke);
        break;

      case TavernVectorGlyph.guide:
        // 新手指南手册（书脊 + 书签 + 目录线）
        final cover = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.18, h * 0.14, w * 0.64, h * 0.72),
          Radius.circular(w * 0.11),
        );
        canvas.drawRRect(cover, stroke);
        canvas.drawLine(
          Offset(w * 0.34, h * 0.15),
          Offset(w * 0.34, h * 0.85),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.46, h * 0.36),
          Offset(w * 0.69, h * 0.36),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.46, h * 0.52),
          Offset(w * 0.69, h * 0.52),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.46, h * 0.68),
          Offset(w * 0.61, h * 0.68),
          stroke,
        );
        break;

      case TavernVectorGlyph.community:
        // 双气泡站长交流群
        final mainBubble = Path()
          ..moveTo(w * 0.22, h * 0.20)
          ..lineTo(w * 0.68, h * 0.20)
          ..quadraticBezierTo(w * 0.78, h * 0.20, w * 0.78, h * 0.30)
          ..lineTo(w * 0.78, h * 0.52)
          ..quadraticBezierTo(w * 0.78, h * 0.62, w * 0.68, h * 0.62)
          ..lineTo(w * 0.34, h * 0.62)
          ..lineTo(w * 0.18, h * 0.74)
          ..lineTo(w * 0.20, h * 0.62)
          ..quadraticBezierTo(w * 0.12, h * 0.60, w * 0.12, h * 0.52)
          ..lineTo(w * 0.12, h * 0.30)
          ..quadraticBezierTo(w * 0.12, h * 0.20, w * 0.22, h * 0.20)
          ..close();
        canvas.drawPath(mainBubble, stroke);
        final subBubble = Path()
          ..moveTo(w * 0.78, h * 0.44)
          ..lineTo(w * 0.82, h * 0.44)
          ..quadraticBezierTo(w * 0.89, h * 0.44, w * 0.89, h * 0.52)
          ..lineTo(w * 0.89, h * 0.68)
          ..quadraticBezierTo(w * 0.89, h * 0.76, w * 0.81, h * 0.76)
          ..lineTo(w * 0.78, h * 0.76)
          ..lineTo(w * 0.82, h * 0.86)
          ..lineTo(w * 0.66, h * 0.76)
          ..lineTo(w * 0.48, h * 0.76)
          ..quadraticBezierTo(w * 0.42, h * 0.76, w * 0.42, h * 0.70);
        canvas.drawPath(subBubble, stroke);
        canvas.drawCircle(Offset(w * 0.35, h * 0.41), w * 0.042, fill);
        canvas.drawCircle(Offset(w * 0.55, h * 0.41), w * 0.042, fill);
        break;

      case TavernVectorGlyph.back:
        final back = Path()
          ..moveTo(w * 0.64, h * 0.20)
          ..lineTo(w * 0.32, h * 0.50)
          ..lineTo(w * 0.64, h * 0.80);
        canvas.drawPath(back, stroke);
        break;

      case TavernVectorGlyph.shield:
        final shield = Path()
          ..moveTo(w * 0.50, h * 0.14)
          ..lineTo(w * 0.82, h * 0.26)
          ..lineTo(w * 0.82, h * 0.52)
          ..quadraticBezierTo(w * 0.82, h * 0.76, w * 0.50, h * 0.88)
          ..quadraticBezierTo(w * 0.18, h * 0.76, w * 0.18, h * 0.52)
          ..lineTo(w * 0.18, h * 0.26)
          ..close();
        canvas.drawPath(shield, stroke);
        final check = Path()
          ..moveTo(w * 0.36, h * 0.51)
          ..lineTo(w * 0.46, h * 0.61)
          ..lineTo(w * 0.65, h * 0.40);
        canvas.drawPath(check, stroke);
        break;

      case TavernVectorGlyph.logout:
        final frame = Path()
          ..moveTo(w * 0.54, h * 0.18)
          ..lineTo(w * 0.26, h * 0.18)
          ..quadraticBezierTo(w * 0.18, h * 0.18, w * 0.18, h * 0.26)
          ..lineTo(w * 0.18, h * 0.74)
          ..quadraticBezierTo(w * 0.18, h * 0.82, w * 0.26, h * 0.82)
          ..lineTo(w * 0.54, h * 0.82);
        canvas.drawPath(frame, stroke);
        canvas.drawLine(
          Offset(w * 0.44, h * 0.50),
          Offset(w * 0.84, h * 0.50),
          stroke,
        );
        final arrow = Path()
          ..moveTo(w * 0.68, h * 0.34)
          ..lineTo(w * 0.84, h * 0.50)
          ..lineTo(w * 0.68, h * 0.66);
        canvas.drawPath(arrow, stroke);
        break;

      case TavernVectorGlyph.volumeOff:
        // 精致喇叭轮廓 + 清晰静音斜杠
        final speakerOff = Path()
          ..moveTo(w * 0.14, h * 0.38)
          ..lineTo(w * 0.32, h * 0.38)
          ..lineTo(w * 0.54, h * 0.20)
          ..lineTo(w * 0.54, h * 0.80)
          ..lineTo(w * 0.32, h * 0.62)
          ..lineTo(w * 0.14, h * 0.62)
          ..close();
        canvas.drawPath(speakerOff, stroke);
        canvas.drawLine(
          Offset(w * 0.68, h * 0.36),
          Offset(w * 0.88, h * 0.64),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.88, h * 0.36),
          Offset(w * 0.68, h * 0.64),
          stroke,
        );
        break;

      case TavernVectorGlyph.volumeUp:
        // 精致喇叭轮廓 + 双层声波弧
        final speakerOn = Path()
          ..moveTo(w * 0.12, h * 0.38)
          ..lineTo(w * 0.30, h * 0.38)
          ..lineTo(w * 0.52, h * 0.20)
          ..lineTo(w * 0.52, h * 0.80)
          ..lineTo(w * 0.30, h * 0.62)
          ..lineTo(w * 0.12, h * 0.62)
          ..close();
        canvas.drawPath(speakerOn, stroke);
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(w * 0.54, h * 0.50),
            width: w * 0.36,
            height: h * 0.40,
          ),
          -0.78,
          1.56,
          false,
          stroke,
        );
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(w * 0.54, h * 0.50),
            width: w * 0.64,
            height: h * 0.68,
          ),
          -0.82,
          1.64,
          false,
          stroke,
        );
        break;

      case TavernVectorGlyph.effectsSpark:
        // 星尘特效：中心星辉 + 环绕微光点
        final star = Path()
          ..moveTo(w * 0.50, h * 0.14)
          ..quadraticBezierTo(w * 0.52, h * 0.46, w * 0.86, h * 0.50)
          ..quadraticBezierTo(w * 0.52, h * 0.54, w * 0.50, h * 0.86)
          ..quadraticBezierTo(w * 0.48, h * 0.54, w * 0.14, h * 0.50)
          ..quadraticBezierTo(w * 0.48, h * 0.46, w * 0.50, h * 0.14)
          ..close();
        canvas.drawPath(star, fill);
        canvas.drawCircle(Offset(w * 0.22, h * 0.24), w * 0.065, fill);
        canvas.drawCircle(Offset(w * 0.80, h * 0.24), w * 0.055, fill);
        canvas.drawCircle(Offset(w * 0.24, h * 0.78), w * 0.050, fill);
        canvas.drawCircle(Offset(w * 0.78, h * 0.78), w * 0.065, fill);
        break;

      case TavernVectorGlyph.themeStars:
        // 双晶星芒主题图标
        final bigStar = Path()
          ..moveTo(w * 0.42, h * 0.14)
          ..quadraticBezierTo(w * 0.44, h * 0.44, w * 0.72, h * 0.48)
          ..quadraticBezierTo(w * 0.44, h * 0.52, w * 0.42, h * 0.84)
          ..quadraticBezierTo(w * 0.40, h * 0.52, w * 0.12, h * 0.48)
          ..quadraticBezierTo(w * 0.40, h * 0.44, w * 0.42, h * 0.14)
          ..close();
        canvas.drawPath(bigStar, fill);
        final smallStar = Path()
          ..moveTo(w * 0.76, h * 0.18)
          ..quadraticBezierTo(w * 0.77, h * 0.30, w * 0.90, h * 0.32)
          ..quadraticBezierTo(w * 0.77, h * 0.34, w * 0.76, h * 0.46)
          ..quadraticBezierTo(w * 0.75, h * 0.34, w * 0.62, h * 0.32)
          ..quadraticBezierTo(w * 0.75, h * 0.30, w * 0.76, h * 0.18)
          ..close();
        canvas.drawPath(smallStar, fill);
        break;

      case TavernVectorGlyph.arrowForward:
        canvas.drawLine(
          Offset(w * 0.20, h * 0.50),
          Offset(w * 0.78, h * 0.50),
          stroke,
        );
        final head = Path()
          ..moveTo(w * 0.54, h * 0.26)
          ..lineTo(w * 0.78, h * 0.50)
          ..lineTo(w * 0.54, h * 0.74);
        canvas.drawPath(head, stroke);
        break;

      case TavernVectorGlyph.modelHub:
        // 双核密钥接口与声波芯片（模型与语音接口中心）
        final chip = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.26, h * 0.26, w * 0.48, h * 0.48),
          Radius.circular(w * 0.11),
        );
        canvas.drawRRect(chip, stroke);
        // 内部三柱声波/算力纹
        canvas.drawLine(
          Offset(w * 0.40, h * 0.45),
          Offset(w * 0.40, h * 0.55),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.50, h * 0.38),
          Offset(w * 0.50, h * 0.62),
          stroke,
        );
        canvas.drawLine(
          Offset(w * 0.60, h * 0.43),
          Offset(w * 0.60, h * 0.57),
          stroke,
        );
        // 四周接口引脚
        for (final pos in [0.39, 0.61]) {
          canvas.drawLine(
            Offset(w * pos, h * 0.13),
            Offset(w * pos, h * 0.26),
            stroke,
          );
          canvas.drawLine(
            Offset(w * pos, h * 0.74),
            Offset(w * pos, h * 0.87),
            stroke,
          );
          canvas.drawLine(
            Offset(w * 0.13, h * pos),
            Offset(w * 0.26, h * pos),
            stroke,
          );
          canvas.drawLine(
            Offset(w * 0.74, h * pos),
            Offset(w * 0.87, h * pos),
            stroke,
          );
        }
        break;

      case TavernVectorGlyph.download:
        // 下载箭头 + 托盘底座
        canvas.drawLine(
          Offset(w * 0.50, h * 0.16),
          Offset(w * 0.50, h * 0.64),
          stroke,
        );
        final downHead = Path()
          ..moveTo(w * 0.30, h * 0.45)
          ..lineTo(w * 0.50, h * 0.66)
          ..lineTo(w * 0.70, h * 0.45);
        canvas.drawPath(downHead, stroke);
        final tray = Path()
          ..moveTo(w * 0.18, h * 0.66)
          ..lineTo(w * 0.18, h * 0.82)
          ..lineTo(w * 0.82, h * 0.82)
          ..lineTo(w * 0.82, h * 0.66);
        canvas.drawPath(tray, stroke);
        break;

      case TavernVectorGlyph.fullscreen:
        // 四角全屏框线
        const m = 0.18;
        const arm = 0.22;
        final tl = Path()
          ..moveTo(w * m, h * (m + arm))
          ..lineTo(w * m, h * m)
          ..lineTo(w * (m + arm), h * m);
        final tr = Path()
          ..moveTo(w * (1 - m - arm), h * m)
          ..lineTo(w * (1 - m), h * m)
          ..lineTo(w * (1 - m), h * (m + arm));
        final bl = Path()
          ..moveTo(w * m, h * (1 - m - arm))
          ..lineTo(w * m, h * (1 - m))
          ..lineTo(w * (m + arm), h * (1 - m));
        final br = Path()
          ..moveTo(w * (1 - m - arm), h * (1 - m))
          ..lineTo(w * (1 - m), h * (1 - m))
          ..lineTo(w * (1 - m), h * (1 - m - arm));
        canvas.drawPath(tl, stroke);
        canvas.drawPath(tr, stroke);
        canvas.drawPath(bl, stroke);
        canvas.drawPath(br, stroke);
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _TavernVectorIconPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}

/// 二级页面轻量主题极光氛围幕布（移动端/平板端及桌面非壁纸场景共用，彻底消除纯黑/纯灰单调底色）
class TavernAmbientPageBackdrop extends ConsumerWidget {
  const TavernAmbientPageBackdrop({
    super.key,
    required this.child,
    this.showWallpaperVeil = true,
  });

  final Widget child;
  final bool showWallpaperVeil;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final isWide = MediaQuery.sizeOf(context).width >= 680;
    final customBg = prefs.customHomeBackgroundUrl?.trim() ?? '';

    return Stack(
      fit: StackFit.expand,
      children: [
        if (showWallpaperVeil && (tokens.hasHomeHeroBanner || customBg.isNotEmpty))
          IgnorePointer(
            child: Opacity(
              opacity: tokens.isDark ? 0.24 : 0.18,
              child: RepaintBoundary(
                child: TavernPortraitImage(
                  source: customBg.isNotEmpty
                      ? customBg
                      : prefs.preset.wallpaperAssetFor(isWide: isWide),
                  enableVideo: false,
                  maxDecodeWidth:
                      recommendedBackdropDecodeWidth(context, desktopMax: 1600),
                  alignment: prefs.preset.wallpaperAlignment,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
        // 主题双角柔光极光网格，赋予页面与大厅一致的通透层次感
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tokens.accent.withOpacityCompat(tokens.isDark ? 0.14 : 0.09),
                  tokens.scaffoldBg
                      .withOpacityCompat(tokens.isDark ? 0.72 : 0.78),
                  tokens.secondaryAccent
                      .withOpacityCompat(tokens.isDark ? 0.12 : 0.08),
                ],
                stops: const [0.0, 0.52, 1.0],
              ),
            ),
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.85, -0.85),
                radius: 1.15,
                colors: [
                  tokens.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.10),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// 全站二级页面统一高定骨架：
/// - 桌面端（>= 960）：直接进入与大厅同源的 2K 主题壁纸 + 双角极光 + 悬浮琉璃工作室舞台（DesktopPageStageWrapper）
/// - 手机/平板端（< 960）：半透明主题色顶栏 + TavernAmbientPageBackdrop 氛围幕布，彻底告别纯黑死板底色
class TavernSecondaryPageScaffold extends StatelessWidget {
  const TavernSecondaryPageScaffold({
    super.key,
    required this.title,
    required this.body,
    this.subtitle,
    this.glyph,
    this.actions,
    this.desktopActions,
    this.onBack,
    this.backLabel = '返回大厅',
    this.desktopMaxWidth = 1120,
    this.footer,
    this.stageKey,
    this.showWallpaperVeilOnMobile = true,
  });

  final String title;
  final String? subtitle;
  final TavernVectorGlyph? glyph;
  final Widget body;
  final List<Widget>? actions;
  final List<Widget>? desktopActions;
  final VoidCallback? onBack;
  final String backLabel;
  final double desktopMaxWidth;
  final Widget? footer;
  final Key? stageKey;
  final bool showWallpaperVeilOnMobile;

  void _handleBack(BuildContext context) {
    if (onBack != null) {
      onBack!();
      return;
    }
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    if (isDesktopTavernLayout(context)) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: desktopMaxWidth,
          stageKey: stageKey,
          title: title,
          subtitle: subtitle,
          glyph: glyph,
          backLabel: backLabel,
          onBack: () => _handleBack(context),
          actions: desktopActions ?? actions,
          footer: footer,
          child: body,
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        backgroundColor: tokens.surfaceElevated.withOpacityCompat(
          tokens.isDark ? 0.88 : 0.94,
        ),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(
            height: 1,
            color: tokens.glassBorder.withOpacityCompat(0.7),
          ),
        ),
        leading: IconButton(
          tooltip: '返回',
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            size: 19,
            color: tokens.primaryText,
          ),
          onPressed: () => _handleBack(context),
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 16.5,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
        actions: actions,
      ),
      body: TavernAmbientPageBackdrop(
        showWallpaperVeil: showWallpaperVeilOnMobile,
        child: body,
      ),
    );
  }
}

/// 桌面端二级页面高定剧场舞台包装器（角色工坊、提示词预设、游乐厅、钱包、外观设置、新手指南、世界书管理等）
/// - 手机/平板端（< 960）：包裹轻量主题壁纸与双角极光氛围幕布 + 平板限宽，彻底消除平淡纯色底
/// - 桌面端（>= 960）：全屏铺满当前主题 2K 壁纸与通透柔光极光景深遮罩，内容区居中呈现为高定悬浮琉璃工作室，
///   传入 [title] 时自动渲染与桌面大厅/聊天室同源的悬浮琉璃顶栏（「返回大厅」胶囊 + 徽章标题 + 右侧操作组）
class DesktopPageStageWrapper extends ConsumerWidget {
  const DesktopPageStageWrapper({
    super.key,
    required this.child,
    this.maxWidth = 1120,
    this.title,
    this.subtitle,
    this.glyph,
    this.actions,
    this.onBack,
    this.backLabel = '返回大厅',
    this.footer,
    this.stageKey,
  });

  final Widget child;
  final double maxWidth;
  final String? title;
  final String? subtitle;
  final TavernVectorGlyph? glyph;
  final List<Widget>? actions;
  final VoidCallback? onBack;
  final String backLabel;
  final Widget? footer;
  final Key? stageKey;

  void _defaultBack(BuildContext context) {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isDesktopTavernLayout(context)) {
      return TavernAmbientPageBackdrop(
        child: TavernTabletContentConstraint(
          maxWidth: 760,
          horizontalPadding: 16,
          child: child,
        ),
      );
    }

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final desktopPrefs = ref.watch(desktopWorkspacePrefsProvider);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    // 按 1024 / 1280 / 1440 / 1920+ 四档断点渐进放大工作台，避免小桌面过密、超大屏过窄
    final effectiveMaxWidth = isWindowsDesktopApp
        ? (maxWidth >= 900
            ? desktopProgressiveMaxWidth(viewportWidth, requested: maxWidth)
            : maxWidth)
        : maxWidth;
    final baseParticleBudget = desktopParticleBudget(viewportWidth);
    final stardustDensity = switch (desktopPrefs.fxProfile) {
      DesktopFxProfile.cinematic => baseParticleBudget,
      DesktopFxProfile.balanced => (baseParticleBudget * 0.65).round(),
      DesktopFxProfile.calm => 0,
    };
    final outerMargin = desktopOuterMargin(viewportWidth);
    final customBg = prefs.customHomeBackgroundUrl?.trim() ?? '';

    return Stack(
      fit: StackFit.expand,
      children: [
        if (tokens.hasHomeHeroBanner || customBg.isNotEmpty)
          RepaintBoundary(
            child: TavernPortraitImage(
              source: customBg.isNotEmpty
                  ? customBg
                  : prefs.preset.wallpaperAssetFor(isWide: true),
              enableVideo: true,
              maxDecodeWidth: 2560,
              alignment: prefs.preset.wallpaperAlignment,
              fit: BoxFit.cover,
            ),
          ),
        // 通透景深遮罩 + 双角主题极光泛光，让 2K 壁纸在琉璃舞台背后柔和呼吸而非被死黑压闷
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tokens.scaffoldBg.withOpacityCompat(
                    tokens.isDark
                        ? (isWindowsDesktopApp ? 0.46 : 0.54)
                        : (isWindowsDesktopApp ? 0.56 : 0.64),
                  ),
                  tokens.scaffoldBg.withOpacityCompat(
                    tokens.isDark
                        ? (isWindowsDesktopApp ? 0.68 : 0.74)
                        : (isWindowsDesktopApp ? 0.74 : 0.80),
                  ),
                ],
              ),
            ),
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.82, -0.78),
                radius: 1.05,
                colors: [
                  tokens.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.11),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.86, 0.82),
                radius: 1.0,
                colors: [
                  tokens.secondaryAccent
                      .withOpacityCompat(tokens.isDark ? 0.14 : 0.09),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        if (isWindowsDesktopApp && stardustDensity > 0)
          DesktopAmbientStardustStage(
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            isDark: tokens.isDark,
            density: stardustDensity,
          )
        else if (prefs.preset.ambientEffect != ThemeAmbientEffectType.none &&
            prefs.effectLevel != AmbientEffectLevel.minimal &&
            baseParticleBudget > 0)
          ThemeAmbientOverlay(
            effectType: prefs.preset.ambientEffect,
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            particleCount: baseParticleBudget,
            isDark: tokens.isDark,
            level: prefs.effectLevel,
          ),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final safeMaxW = constraints.maxWidth.isFinite
                  ? math.min(
                      effectiveMaxWidth,
                      math.max(320.0, constraints.maxWidth - outerMargin * 2),
                    )
                  : effectiveMaxWidth;
              return Center(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    outerMargin,
                    isCompactDesktopLayout(context) ? 12 : 14,
                    outerMargin,
                    isCompactDesktopLayout(context) ? 12 : 16,
                  ),
                  child: ConstrainedBox(
                    key: stageKey ?? const Key('desktop_stage_container'),
                    constraints: BoxConstraints(maxWidth: safeMaxW),
                    child: GlassSurface(
                      blur: (prefs.glassBlur).clamp(12.0, 16.0),
                  color: tokens.surfaceElevated.withOpacityCompat(
                    tokens.isDark
                        ? (isWindowsDesktopApp ? 0.76 : 0.82)
                        : (isWindowsDesktopApp ? 0.86 : 0.90),
                  ),
                  borderColor: tokens.accent.withOpacityCompat(0.32),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: tokens.accent.withOpacityCompat(
                        tokens.isDark ? 0.16 : 0.09,
                      ),
                      blurRadius: 36,
                      spreadRadius: 1,
                      offset: const Offset(0, 10),
                    ),
                    BoxShadow(
                      color: Colors.black.withOpacityCompat(
                        tokens.isDark ? 0.36 : 0.09,
                      ),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ],
                  child: Material(
                    type: MaterialType.transparency,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (isWindowsDesktopApp)
                          DesktopAuroraBorderLine(
                            primaryColor: tokens.accent,
                            secondaryColor: tokens.secondaryAccent,
                            height: 1.5,
                            opacity: 0.82,
                          ),
                        if (title != null)
                          _DesktopStageHeader(
                            title: title!,
                            subtitle: subtitle,
                            glyph: glyph,
                            backLabel: backLabel,
                            onBack: onBack ?? () => _defaultBack(context),
                            actions: actions,
                          ),
                        Expanded(child: child),
                        if (footer != null)
                          Container(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
                            decoration: BoxDecoration(
                              color: tokens.surfaceElevated.withOpacityCompat(
                                tokens.isDark ? 0.65 : 0.78,
                              ),
                              border: Border(
                                top: BorderSide(
                                  color:
                                      tokens.glassBorder.withOpacityCompat(0.75),
                                ),
                              ),
                            ),
                            child: footer,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
            },
          ),
        ),
      ],
    );
  }
}

/// 桌面端二级页统一高定悬浮顶栏（与桌面大厅顶部指挥栏、聊天室左翼返回胶囊视觉一脉相承）
class _DesktopStageHeader extends StatefulWidget {
  const _DesktopStageHeader({
    required this.title,
    this.subtitle,
    this.glyph,
    required this.backLabel,
    required this.onBack,
    this.actions,
  });

  final String title;
  final String? subtitle;
  final TavernVectorGlyph? glyph;
  final String backLabel;
  final VoidCallback onBack;
  final List<Widget>? actions;

  @override
  State<_DesktopStageHeader> createState() => _DesktopStageHeaderState();
}

class _DesktopStageHeaderState extends State<_DesktopStageHeader> {
  bool _backHovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      key: const Key('desktop_stage_header'),
      padding: const EdgeInsets.fromLTRB(18, 13, 18, 13),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tokens.accent.withOpacityCompat(tokens.isDark ? 0.11 : 0.08),
            tokens.secondaryAccent.withOpacityCompat(tokens.isDark ? 0.05 : 0.04),
            Colors.transparent,
          ],
        ),
        border: Border(
          bottom: BorderSide(
            color: tokens.glassBorder.withOpacityCompat(0.85),
          ),
        ),
      ),
      child: Row(
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _backHovered = true),
            onExit: (_) => setState(() => _backHovered = false),
            child: GestureDetector(
              onTap: widget.onBack,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7.5,
                ),
                decoration: BoxDecoration(
                  color: _backHovered
                      ? tokens.accent.withOpacityCompat(0.16)
                      : tokens.surfaceGlass.withOpacityCompat(
                          tokens.isDark ? 0.72 : 0.85,
                        ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _backHovered
                        ? tokens.accent.withOpacityCompat(0.55)
                        : tokens.glassBorder,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TavernVectorIcon(
                      TavernVectorGlyph.back,
                      size: 14,
                      color: _backHovered ? tokens.accent : tokens.primaryText,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      widget.backLabel,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color:
                            _backHovered ? tokens.accent : tokens.primaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 14),
            color: tokens.glassBorder.withOpacityCompat(0.85),
          ),
          if (widget.glyph != null) ...[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    tokens.accent.withOpacityCompat(0.22),
                    tokens.secondaryAccent.withOpacityCompat(0.14),
                  ],
                ),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: tokens.accent.withOpacityCompat(0.36),
                ),
              ),
              alignment: Alignment.center,
              child: TavernVectorIcon(
                widget.glyph!,
                size: 18,
                color: tokens.accent,
              ),
            ),
            const SizedBox(width: 11),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: tokens.primaryText,
                    letterSpacing: 0.2,
                  ),
                ),
                if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 1.5),
                  Text(
                    widget.subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.8,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (widget.actions != null && widget.actions!.isNotEmpty) ...[
            const SizedBox(width: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: widget.actions!,
            ),
          ],
        ],
      ),
    );
  }
}
