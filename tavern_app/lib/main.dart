import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/android_update.dart';
import 'core/router/app_router.dart';
import 'core/theme/tavern_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 限制全局图片内存纹理池上限，防止角色卡/动态立绘增多后网页标签页或手机端内存暴涨卡顿
  final imageCache = PaintingBinding.instance.imageCache;
  imageCache.maximumSize = kIsWeb ? 80 : 100;
  imageCache.maximumSizeBytes =
      kIsWeb ? 64 * 1024 * 1024 : 80 * 1024 * 1024;
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
  );
  runApp(const ProviderScope(child: TavernApp()));
}

class TavernApp extends ConsumerWidget {
  const TavernApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(uiPreferencesProvider);
    final router = ref.watch(appRouterProvider);
    return MaterialApp.router(
      title: '墨屿酒馆',
      debugShowCheckedModeBanner: false,
      theme: buildTavernTheme(prefs.preset),
      routerConfig: router,
      builder: (_, child) => UpdateObserver(child: child!),
    );
  }
}
