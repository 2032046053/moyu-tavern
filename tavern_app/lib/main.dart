import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/android_update.dart';
import 'core/platform/desktop_media_init.dart';
import 'core/platform/desktop_window_helper.dart';
import 'core/platform/web_env_helper.dart';
import 'core/router/app_router.dart';
import 'core/theme/tavern_theme.dart';
import 'core/windows_update.dart';
import 'shared/widgets/desktop_cinema_fx.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ensureDesktopMediaInitialized();
  // 限制全局图片内存纹理池上限：手机网页/微信内置 WebView 严格收敛至 24MB 防 OOM 崩溃，
  // 电脑网页保持 64MB，原生 Android App 保持 80MB，Windows 原生桌面客户端放宽至 160MB 发挥高清缓存优势
  final isCompactWeb = kIsWeb &&
      (isMobileUserAgent ||
          isConstrainedInAppWebView ||
          (webInitialViewportWidth > 0 && webInitialViewportWidth < 960));
  final isWindowsDesktop =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  final imageCache = PaintingBinding.instance.imageCache;
  imageCache.maximumSize = isCompactWeb
      ? 32
      : (isWindowsDesktop ? 160 : (kIsWeb ? 80 : 100));
  imageCache.maximumSizeBytes = isCompactWeb
      ? 24 * 1024 * 1024
      : (isWindowsDesktop
          ? 160 * 1024 * 1024
          : (kIsWeb ? 64 * 1024 * 1024 : 80 * 1024 * 1024));
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
  );
  runApp(const ProviderScope(child: TavernApp()));
}

class TavernApp extends ConsumerStatefulWidget {
  const TavernApp({super.key});

  @override
  ConsumerState<TavernApp> createState() => _TavernAppState();
}

class _TavernAppState extends ConsumerState<TavernApp> {
  Timer? _winUpdateTimer;

  @override
  void initState() {
    super.initState();
    if (supportsWindowsUpdate && kWindowsBuildNumber > 0) {
      _winUpdateTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) {
          checkWindowsUpdate();
        }
      });
    }
  }

  @override
  void dispose() {
    _winUpdateTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(uiPreferencesProvider);
    final router = ref.watch(appRouterProvider);
    return MaterialApp.router(
      title: '墨屿酒馆',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const TavernScrollBehavior(),
      theme: buildTavernTheme(prefs.preset),
      routerConfig: router,
      builder: (_, child) => DesktopShortcutScope(
        router: router,
        child: UpdateObserver(child: child!),
      ),
    );
  }
}
