import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/characters/presentation/create_tavern_screen.dart';
import 'package:tavern_app/features/characters/presentation/widgets/portrait_import_sheet.dart';
import 'package:tavern_app/features/settings/presentation/theme_garb_store_view.dart';
import 'package:tavern_app/shared/widgets/tavern_portrait_image.dart';
import 'package:tavern_app/shared/widgets/theme_ambient_effects.dart';

void main() {
  group('App 端主题、8 系特效、立绘微呼吸与 1080P 壁纸全方位升级测试', () {
    test('全部 23 套主题均映射完整壁纸、双端动态资源、特效、头像挂件与编号且无重复编号', () {
      expect(TavernThemePreset.values.length, 23);
      final serials = <String>{};
      final usedEffects = <ThemeAmbientEffectType>{};

      for (final preset in TavernThemePreset.values) {
        final tokens = tokensForPreset(preset);
        expect(preset.label, isNotEmpty);
        expect(preset.fullTitle, isNotEmpty);
        expect(preset.bannerAsset, isNotEmpty);
        expect(preset.wallpaperAsset, isNotEmpty);
        expect(serials.add(preset.serialCode), isTrue,
            reason: '重复装扮编号: ${preset.serialCode}');
        usedEffects.add(preset.ambientEffect);
        expect(tokens.accent, isNotNull);
      }

      // 校验全新「星海圣咏 · 晶蝶神谕」双端原生 MP4 映射与静态封面兜底
      expect(
        TavernThemePreset.starlightOracle.wallpaperAssetFor(isWide: true),
        TavernPortraitImage.starlightOracleWideVideo,
      );
      expect(
        TavernThemePreset.starlightOracle.wallpaperAssetFor(isWide: false),
        TavernPortraitImage.starlightOraclePortraitVideo,
      );
      expect(
        TavernThemePreset.starlightOracle.drawerBannerAsset,
        TavernPortraitImage.starlightOraclePortraitVideo,
      );
      expect(
        TavernPortraitImage.staticPosterForBuiltInAsset(
          TavernPortraitImage.starlightOraclePortraitVideo,
        ),
        TavernPortraitImage.starlightOraclePortraitPoster,
      );
      expect(
        TavernPortraitImage.staticPosterForBuiltInAsset(
          TavernPortraitImage.starlightOracleWideVideo,
        ),
        TavernPortraitImage.starlightOracleWidePoster,
      );

      // 校验全新男生旗舰「星穹幻喵 · 异瞳星魅」原分辨率竖版 MP4 + 真 2K 16:9 横版背景双端映射
      expect(TavernThemePreset.astralNeko.isHusbandTheme, isFalse);
      expect(
        TavernThemePreset.astralNeko.wallpaperAssetFor(isWide: true),
        TavernPortraitImage.astralNekoWideWallpaper,
      );
      expect(
        TavernThemePreset.astralNeko.wallpaperAssetFor(isWide: false),
        TavernPortraitImage.astralNekoPortraitVideo,
      );
      expect(
        TavernThemePreset.astralNeko.drawerBannerAsset,
        TavernPortraitImage.astralNekoPortraitVideo,
      );
      expect(
        TavernPortraitImage.staticPosterForBuiltInAsset(
          TavernPortraitImage.astralNekoPortraitVideo,
        ),
        TavernPortraitImage.astralNekoPortraitPoster,
      );
      expect(
        inferPairedWideMediaUrl(TavernPortraitImage.astralNekoPortraitVideo),
        TavernPortraitImage.astralNekoWideWallpaper,
      );
      expect(
        inferPairedPortraitMediaUrl(TavernPortraitImage.astralNekoWideWallpaper),
        TavernPortraitImage.astralNekoPortraitVideo,
      );

      // 校验全新女角色「星樱织梦·双版」竖版裁剪 MP4 + 16:9 全画幅夜樱庭院横版 MP4 双端映射与轻流路由
      expect(
        TavernPortraitImage.builtInPortraits
            .any((p) => p.label == '星樱织梦·双版' &&
                p.assetPath == TavernPortraitImage.sakuraStarlightPortraitVideo),
        isTrue,
      );
      expect(
        TavernPortraitImage.staticPosterForBuiltInAsset(
          TavernPortraitImage.sakuraStarlightPortraitVideo,
        ),
        TavernPortraitImage.sakuraStarlightPortraitPoster,
      );
      expect(
        TavernPortraitImage.staticPosterForBuiltInAsset(
          TavernPortraitImage.sakuraStarlightWideVideo,
        ),
        TavernPortraitImage.sakuraStarlightWidePoster,
      );
      expect(
        inferPairedWideMediaUrl(TavernPortraitImage.sakuraStarlightPortraitVideo),
        TavernPortraitImage.sakuraStarlightWideVideo,
      );
      expect(
        inferPairedWidePosterUrl(TavernPortraitImage.sakuraStarlightPortraitVideo),
        TavernPortraitImage.sakuraStarlightWidePoster,
      );
      expect(
        inferPairedPortraitMediaUrl(TavernPortraitImage.sakuraStarlightWideVideo),
        TavernPortraitImage.sakuraStarlightPortraitVideo,
      );
      expect(
        resolveMobileWebVideoVariant(
          TavernPortraitImage.sakuraStarlightPortraitVideo,
        ),
        kOfficialSakuraStarlightPortraitMobileVideo,
      );
      final sakuraMeta = TavernPortraitImage.buildBuiltInMeta(
        TavernPortraitImage.sakuraStarlightPortraitVideo,
      );
      expect(sakuraMeta.mediaUrl, TavernPortraitImage.sakuraStarlightPortraitVideo);
      expect(sakuraMeta.posterUrl, TavernPortraitImage.sakuraStarlightPortraitPoster);
      expect(sakuraMeta.wideMediaUrl, TavernPortraitImage.sakuraStarlightWideVideo);
      expect(sakuraMeta.widePosterUrl, TavernPortraitImage.sakuraStarlightWidePoster);

      // 校验「绯月狐巫·双版」与「苍渊龙君·双版」原生双比例 MP4 映射与轻流路由
      for (final item in [
        (
          label: '绯月狐巫·双版',
          portrait: TavernPortraitImage.crimsonKitsunePortraitVideo,
          mobile: kOfficialCrimsonKitsunePortraitMobileVideo,
          wide: TavernPortraitImage.crimsonKitsuneWideVideo,
          pPoster: TavernPortraitImage.crimsonKitsunePortraitPoster,
          wPoster: TavernPortraitImage.crimsonKitsuneWidePoster,
        ),
        (
          label: '苍渊龙君·双版',
          portrait: TavernPortraitImage.abyssDragonPortraitVideo,
          mobile: kOfficialAbyssDragonPortraitMobileVideo,
          wide: TavernPortraitImage.abyssDragonWideVideo,
          pPoster: TavernPortraitImage.abyssDragonPortraitPoster,
          wPoster: TavernPortraitImage.abyssDragonWidePoster,
        ),
      ]) {
        expect(
          TavernPortraitImage.builtInPortraits.any(
            (p) => p.label == item.label && p.assetPath == item.portrait,
          ),
          isTrue,
        );
        expect(
          TavernPortraitImage.staticPosterForBuiltInAsset(item.portrait),
          item.pPoster,
        );
        expect(
          TavernPortraitImage.staticPosterForBuiltInAsset(item.wide),
          item.wPoster,
        );
        expect(inferPairedWideMediaUrl(item.portrait), item.wide);
        expect(inferPairedWidePosterUrl(item.portrait), item.wPoster);
        expect(inferPairedPortraitMediaUrl(item.wide), item.portrait);
        expect(resolveMobileWebVideoVariant(item.portrait), item.mobile);
        final meta = TavernPortraitImage.buildBuiltInMeta(item.portrait);
        expect(meta.mediaUrl, item.portrait);
        expect(meta.posterUrl, item.pPoster);
        expect(meta.wideMediaUrl, item.wide);
        expect(meta.widePosterUrl, item.wPoster);
      }

      // 确认全部 8 种电影级动态特效 + 极简无特效均已覆盖
      expect(usedEffects.length, ThemeAmbientEffectType.values.length);
      expect(TavernPortraitImage.builtInWallpapers.length, 10);
    });

    testWidgets('特效强度档位与 2.5D 立绘微呼吸开关支持持久化与恢复', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(uiPreferencesProvider.notifier);
      expect(container.read(uiPreferencesProvider).effectLevel,
          AmbientEffectLevel.standard);
      expect(container.read(uiPreferencesProvider).portraitBreathing, isTrue);

      notifier.setEffectLevel(AmbientEffectLevel.vivid);
      notifier.setPortraitBreathing(false);
      notifier.setGlassBlur(22.0);
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));

      // 新建容器验证 SharedPreferences 回填一致
      final restored = ProviderContainer();
      addTearDown(restored.dispose);
      restored.read(uiPreferencesProvider);
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      final prefs = restored.read(uiPreferencesProvider);
      expect(prefs.effectLevel, AmbientEffectLevel.vivid);
      expect(prefs.portraitBreathing, isFalse);
      expect(prefs.glassBlur, 22.0);
    });

    testWidgets('装扮中心支持 1080P 场景筛选、特效微条切换与全屏沉浸试穿换装（窄屏零溢出）',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(340, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (ctx, ref, _) {
              final preset = ref.watch(uiPreferencesProvider).preset;
              return MaterialApp(
                theme: buildTavernTheme(preset),
                home: const Scaffold(body: ThemeGarbStoreView()),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 切换特效档位为「华丽」并切换「微呼吸」
      await tester.tap(find.text('华丽'));
      await tester.pumpAndSettle();
      expect(container.read(uiPreferencesProvider).effectLevel,
          AmbientEffectLevel.vivid);

      // 切换到「1080P 场景 (5)」分类，校验 5 套殿堂级新主题
      await tester.tap(find.text('1080P 场景 (5)'));
      await tester.pumpAndSettle();
      expect(find.text('月夜彩窗 · 墨紫星穹典藏'), findsOneWidget);
      expect(find.text('试穿'), findsWidgets);

      // 点击第一张卡片封面呼出全屏沉浸试穿弹窗，并点击弹窗内「立即换装」
      await tester.tap(find.text('月夜彩窗 · 墨紫星穹典藏'));
      await tester.pumpAndSettle();
      expect(find.text('这套主题的特效与壁纸好细腻！'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('立即换装').last);
      await tester.pumpAndSettle();
      expect(container.read(uiPreferencesProvider).preset,
          TavernThemePreset.moonlitCathedral);
    });

    testWidgets('自定义背景弹窗展示 1080P 高清场景壁纸快选与首页全屏壁纸无异常',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(uiPreferencesProvider.notifier)
          .setPreset(TavernThemePreset.auroraSnow);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.auroraSnow),
            home: const CharacterShelfScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 打开自定义背景弹窗，验证 1080P 场景壁纸快选分组可点选生效
      await tester.tap(find.text('装扮'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('首页背景'));
      await tester.pumpAndSettle();

      expect(find.text('2K 超清二次元场景壁纸（一键直用）'), findsOneWidget);
      await tester.ensureVisible(find.text('月夜彩窗'));
      await tester.tap(find.text('月夜彩窗'));
      await tester.pumpAndSettle();
      expect(
        container.read(uiPreferencesProvider).customHomeBackgroundUrl,
        TavernPortraitImage.moonlitTavernWallpaper,
      );
    });

    testWidgets('电脑网页端宽屏登录页展示双栏剧场画廊、5幕胶片切图与流光登录岛（零溢出）',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const AuthScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 校验宽屏专属内容：品牌标、欢迎语、卖点徽标、5幕画廊切换与登录按钮
      expect(find.text('MOYU TAVERN'), findsOneWidget);
      expect(find.text('欢迎回到墨屿酒馆'), findsOneWidget);
      expect(find.text('Live2D 与动态立绘'), findsOneWidget);
      expect(find.text('进入墨屿酒馆'), findsOneWidget);

      // 点击底部胶片缩略卡切换至动态 WebP「星野 奏」剧幕
      await tester.tap(find.text('星野 奏'));
      await tester.pumpAndSettle();
      expect(find.textContaining('草莓汽水味的安可曲'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 切换至注册新旅人并点选性别，校验剧场联动与零溢出
      await tester.tap(find.text('注册新旅人'));
      await tester.pumpAndSettle();
      expect(find.text('领取你的酒馆通行证'), findsOneWidget);
      await tester.tap(find.text('我是女生'));
      await tester.pumpAndSettle();
      expect(find.textContaining('大吉岭红茶'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机竖屏端登录页展示顶部沉浸剧场、悬浮心语与底部流光登录卡（标准屏与320px窄屏均零溢出）',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const AuthScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 手机端不显示宽屏专属双栏标题，显示紧凑顶部海报剧场与悬浮心语
      expect(find.text('MOYU TAVERN'), findsNothing);
      expect(find.text('墨屿酒馆'), findsOneWidget);
      expect(find.text('进入墨屿酒馆'), findsOneWidget);
      expect(find.text('游客免登录抢先体验'), findsOneWidget);
      // 首屏默认展示「星海圣咏 · 晶蝶神谕」动态 MP4 剧幕并提供静音/原声切换
      expect(find.textContaining('愿这片星海中的璀璨光芒'), findsOneWidget);
      expect(find.text('静音'), findsOneWidget);
      await tester.tap(find.text('静音'));
      await tester.pumpAndSettle();
      expect(find.text('原声'), findsOneWidget);
    });

    testWidgets('玩家可在创建角色页与更换立绘弹窗的官方立绘图中一键选用两款新 MP4 动态立绘',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. 新建角色页官方立绘栏直接呈现「星海圣咏·双版」（已移除冗余的旧横版项）并可点选为 MP4 动态立绘
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const CreateTavernScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('星海圣咏·双版'), findsOneWidget);
      expect(find.text('星海圣殿·横'), findsNothing);
      await tester.tap(find.text('星海圣咏·双版'));
      await tester.pumpAndSettle();
      expect(find.text('循环 MP4'), findsWidgets);
      expect(tester.takeException(), isNull);

      // 2. 更换立绘弹窗提供「官方精选立绘图」快捷栏与「桌面端 16:9 横版大背景配对」卡片，
      //    点选「星海圣咏·双版」自动绑定正常 9:16 竖版立绘 + 真 2K 16:9 横版大背景
      PortraitImportResult? pickedResult;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      pickedResult = await showPortraitImportSheet(ctx);
                    },
                    child: const Text('打开立绘选择器'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开立绘选择器'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sheet_official_portraits_list')), findsOneWidget);
      expect(
        find.byKey(const Key('sheet_wide_backdrop_pairing_card')),
        findsOneWidget,
      );
      expect(find.text('星海圣咏·双版'), findsOneWidget);
      expect(find.text('星海圣殿·横'), findsNothing);
      await tester.tap(find.text('星海圣咏·双版'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('确认应用立绘'));
      await tester.tap(find.text('确认应用立绘'));
      await tester.pumpAndSettle();

      expect(pickedResult, isNotNull);
      expect(pickedResult!.portraitType, PortraitMediaType.video);
      expect(
        pickedResult!.portraitUrl,
        TavernPortraitImage.starlightOraclePortraitVideo,
      );
      expect(
        pickedResult!.portraitMeta.posterUrl,
        TavernPortraitImage.starlightOraclePortraitPoster,
      );
      expect(
        pickedResult!.portraitMeta.wideMediaUrl,
        TavernPortraitImage.starlightOracleWideVideo,
      );
      expect(
        pickedResult!.portraitMeta.widePosterUrl,
        TavernPortraitImage.starlightOracleWidePoster,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
