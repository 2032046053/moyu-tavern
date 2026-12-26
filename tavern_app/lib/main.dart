import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/android_update.dart';
import 'core/audio/tts_audio_player.dart';
import 'core/platform/desktop_file_drop_handler.dart';
import 'core/platform/desktop_media_init.dart';
import 'core/platform/plan_stub.dart' if (dart.library.io) 'core/platform/plan_window.dart';
import 'core/network/tavern_api_client.dart';
import 'core/platform/desktop_palette_launcher.dart';
import 'core/platform/desktop_window_chrome.dart';
import 'core/platform/desktop_window_helper.dart';
import 'core/platform/desktop_workspace_prefs.dart';
import 'core/platform/local_subscription_service.dart';
import 'core/platform/web_env_helper.dart';
import 'core/platform/windows_webview_env.dart';
import 'core/router/app_router.dart';
import 'core/theme/tavern_theme.dart';
import 'core/windows_update.dart';
import 'features/characters/data/mock_character_repository.dart';
import 'features/companion/presentation/companion_controller.dart';
import 'features/settings/presentation/update_changelog_sheet.dart';
import 'shared/widgets/desktop_cinema_fx.dart';
import 'shared/widgets/site_broadcast_overlay.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  ensureDesktopMediaInitialized();
  // 限制全局图片内存纹理池上限：
  // - 手机网页 / 微信内置 WebView 严格收敛至 24MB 防 OOM 崩溃
  // - iPad / 安卓平板系统浏览器放宽至 72MB 匹配 Retina 大屏清晰度
  // - 电脑网页保持 64MB，原生 Android App / 平板 App 保持 96MB，Windows 原生桌面端放宽至 160MB
  final isTabletWeb = kIsWeb && isTabletUserAgent && !isConstrainedInAppWebView;
  final isCompactWeb = kIsWeb &&
      !isTabletWeb &&
      (isMobileUserAgent ||
          isConstrainedInAppWebView ||
          (webInitialViewportWidth > 0 && webInitialViewportWidth < 600));
  final isWindowsDesktop =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  final imageCache = PaintingBinding.instance.imageCache;
  imageCache.maximumSize = isCompactWeb
      ? 32
      : (isWindowsDesktop
          ? 160
          : (isTabletWeb ? 88 : (kIsWeb ? 80 : 110)));
  imageCache.maximumSizeBytes = isCompactWeb
      ? 24 * 1024 * 1024
      : (isWindowsDesktop
          ? 160 * 1024 * 1024
          : (isTabletWeb
              ? 72 * 1024 * 1024
              : (kIsWeb ? 64 * 1024 * 1024 : 96 * 1024 * 1024)));
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
  );
  const app = ProviderScope(child: TavernApp());
  if (!startPlanWindow(args, app)) runApp(app);
}

class TavernApp extends ConsumerStatefulWidget {
  const TavernApp({super.key});

  @override
  ConsumerState<TavernApp> createState() => _TavernAppState();
}

class _TavernAppState extends ConsumerState<TavernApp>
    with WidgetsBindingObserver {
  Timer? _winUpdateTimer;
  DateTime? _lastResumeCloudSyncAt;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scheduleWindowsWebView2Prewarm();
    desktopMuteAudioOnBossKey = () {
      unawaited(TtsAudioPlayer.instance.stop());
    };
    onBeforeWindowsInstallerExit = () async {
      try {
        await TtsAudioPlayer.instance.stop();
      } catch (_) {}
      try {
        localSubscriptionManager.disconnect();
      } catch (_) {}
    };
    if (TavernApiClient.instance.planKind == null &&
        supportsWindowsUpdate &&
        kWindowsBuildNumber > 0) {
      _winUpdateTimer = Timer(const Duration(seconds: 3), () async {
        if (!mounted) return;
        await notifyIfJustUpgradedWindowsBuild(
          onViewChangelog: () {
            final ctx = updateNavigatorKey.currentContext;
            if (ctx != null && ctx.mounted) {
              unawaited(
                showAppChangelogSheet(ctx, preferredPlatform: 'windows'),
              );
            }
          },
        );
        if (mounted) {
          unawaited(checkWindowsUpdate());
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (TavernApiClient.instance.planKind == null &&
        supportsWindowsUpdate &&
        kWindowsBuildNumber > 0) {
      unawaited(checkWindowsUpdate());
    }
    if (!_isWidgetTest && TavernApiClient.instance.hasToken) {
      final now = DateTime.now();
      if (_lastResumeCloudSyncAt == null ||
          now.difference(_lastResumeCloudSyncAt!) >=
              const Duration(seconds: 15)) {
        _lastResumeCloudSyncAt = now;
        unawaited(ref.read(characterListProvider.notifier).syncFromServer());
        unawaited(ref.read(companionDirectoryProvider.notifier).refresh());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _winUpdateTimer?.cancel();
    if (onBeforeWindowsInstallerExit != null) {
      onBeforeWindowsInstallerExit = null;
    }
    localSubscriptionManager.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(uiPreferencesProvider);
    final router = ref.watch(appRouterProvider);
    return ValueListenableBuilder<int>(
      valueListenable: tavernFontVersionNotifier,
      builder: (context, _, __) => MaterialApp.router(
        title: '墨屿酒馆',
        debugShowCheckedModeBanner: false,
        scrollBehavior: const TavernScrollBehavior(),
        theme: buildTavernTheme(prefs.preset, fontPreset: prefs.fontPreset),
        routerConfig: router,
        builder: (builderContext, child) {
          void triggerPalette() {
            final navCtx = updateNavigatorKey.currentState?.overlay?.context ??
                updateNavigatorKey.currentContext;
            if (navCtx == null || !navCtx.mounted) return;
            openGlobalDesktopCommandPalette(
              context: navCtx,
              ref: ref,
              router: router,
            );
          }

          desktopCommandPaletteTrigger = triggerPalette;
          return DesktopShortcutScope(
            router: router,
            child: DesktopWindowChromeShell(
              onOpenCommandPalette: triggerPalette,
              onAlwaysOnTopChanged: (pinned) {
                ref
                    .read(desktopWorkspacePrefsProvider.notifier)
                    .setWindowAlwaysOnTopPref(pinned);
              },
              child: UpdateObserver(
                child: DesktopFileDropObserver(
                  router: router,
                  child: SiteBroadcastObserver(child: child!),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
