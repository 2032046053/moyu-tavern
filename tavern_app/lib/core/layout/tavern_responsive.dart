import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../platform/web_env_helper.dart';
import '../theme/tavern_theme.dart';
import '../../shared/widgets/tavern_portrait_image.dart';
import '../../shared/widgets/theme_ambient_effects.dart';

/// 墨屿酒馆桌面端 / 移动端分界断点
/// - 宽度 < 960：手机端（含手机打开网页端与 Android APK），100% 加载 App 移动端布局
/// - 宽度 >= 960：桌面端网页剧场版，启用悬浮导航侧栏、多列立绘画廊与三栏 Galgame 剧场聊天室
const double kDesktopTavernBreakpoint = 960.0;

/// 超宽桌面断点（自动常驻展开右侧角色聚光台与聊天室右翼控制面板）
const double kUltraWideDesktopBreakpoint = 1320.0;

/// 判断当前窗口是否应启用桌面端华丽剧场布局
bool isDesktopTavernLayout(BuildContext context) {
  return MediaQuery.sizeOf(context).width >= kDesktopTavernBreakpoint;
}

/// 判断当前窗口是否属于超宽屏桌面（>= 1320px）
bool isUltraWideTavernDesktop(BuildContext context) {
  return MediaQuery.sizeOf(context).width >= kUltraWideDesktopBreakpoint;
}

/// 测试期可强制开启手机网页护航模式，用于验证微信/移动浏览器防 OOM 逻辑
bool? debugForceMobileWebMode;

/// 判断当前是否运行在「手机网页端 / 内置 WebView」（内存与 WebGL 显存受限环境）
/// - 电脑网页端（>= 960 且非移动 UA）与原生 Android App（!kIsWeb）均返回 false，零降级保留满血 2K 画质与毛玻璃
bool isMobileWebViewport(BuildContext context) {
  if (debugForceMobileWebMode != null) return debugForceMobileWebMode!;
  if (!kIsWeb) return false;
  final mq = MediaQuery.maybeOf(context);
  if (mq != null && mq.size.width < kDesktopTavernBreakpoint) return true;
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
  if (mq == null) return desktopMax;
  return (mq.size.width * mq.devicePixelRatio)
      .round()
      .clamp(desktopMin, desktopMax);
}

/// 书架卡片 / 装扮列表卡片推荐解码像素宽度（杜绝手机网页在 360px 卡片里硬解 1920px 大图）
int recommendedCardDecodeWidth(
  BuildContext context, {
  int desktopWidth = 1080,
}) {
  if (isMobileWebViewport(context)) {
    return isConstrainedInAppWebView ? 420 : 540;
  }
  return desktopWidth;
}

/// 桌面端二级页面剧场舞台包装器（设置、钱包、角色工坊、提示词预设等）
/// - 手机端（< 960）：零开销直通返回 child
/// - 桌面端（>= 960）：全屏铺满当前主题 1080P 壁纸与柔光特效，内容区优雅居中呈现为悬浮琉璃卡片
class DesktopPageStageWrapper extends ConsumerWidget {
  const DesktopPageStageWrapper({
    super.key,
    required this.child,
    this.maxWidth = 940,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isDesktopTavernLayout(context)) {
      return child;
    }

    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);

    return Stack(
      fit: StackFit.expand,
      children: [
        if (tokens.hasHomeHeroBanner)
          RepaintBoundary(
            child: TavernPortraitImage(
              source: prefs.customHomeBackgroundUrl?.trim().isNotEmpty == true
                  ? prefs.customHomeBackgroundUrl
                  : prefs.preset.wallpaperAssetFor(isWide: true),
              enableVideo: true,
              maxDecodeWidth: 2560,
              alignment: prefs.preset.wallpaperAlignment,
              fit: BoxFit.cover,
            ),
          ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tokens.scaffoldBg.withOpacityCompat(tokens.isDark ? 0.68 : 0.78),
                  tokens.scaffoldBg.withOpacityCompat(tokens.isDark ? 0.86 : 0.90),
                ],
              ),
            ),
          ),
        ),
        if (prefs.preset.ambientEffect != ThemeAmbientEffectType.none &&
            prefs.effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: prefs.preset.ambientEffect,
            primaryColor: tokens.accent,
            secondaryColor: tokens.secondaryAccent,
            particleCount: 18,
            isDark: tokens.isDark,
            level: prefs.effectLevel,
          ),
        Center(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: GlassSurface(
                blur: (prefs.glassBlur + 4).clamp(12.0, 22.0),
                color: tokens.surfaceElevated.withOpacityCompat(
                  tokens.isDark ? 0.80 : 0.88,
                ),
                borderColor: tokens.accent.withOpacityCompat(0.28),
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacityCompat(
                      tokens.isDark ? 0.34 : 0.08,
                    ),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
                child: child,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
