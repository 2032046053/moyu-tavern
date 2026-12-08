import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/characters/presentation/create_tavern_screen.dart';
import 'package:tavern_app/features/settings/presentation/custom_background_sheet.dart';

void main() {
  group('动态立绘与 Live2D 领域模型测试', () {
    test('根据 URL 精确识别 WebP / GIF / MP4 / Live2D 媒体类型', () {
      expect(
        PortraitMediaTypeExt.inferFromUrl('/uploads/portraits/a.webp'),
        PortraitMediaType.animatedImage,
      );
      expect(
        PortraitMediaTypeExt.inferFromUrl('https://cdn.example.com/a.gif'),
        PortraitMediaType.animatedImage,
      );
      expect(
        PortraitMediaTypeExt.inferFromUrl('/uploads/portraits/loop.mp4'),
        PortraitMediaType.video,
      );
      expect(
        PortraitMediaTypeExt.inferFromUrl('/uploads/live2d/x/hero.model3.json'),
        PortraitMediaType.live2d,
      );
      expect(
        PortraitMediaTypeExt.inferFromUrl('/uploads/live2d/x/hero.moc3'),
        PortraitMediaType.live2d,
      );
      expect(
        PortraitMediaTypeExt.inferFromUrl('assets/portraits/seraphina.jpg'),
        PortraitMediaType.image,
      );
    });

    test('Live2D 与 MP4 角色安全解析圆形头像与播放器 URL', () {
      const l2dMeta = PortraitMediaMeta(
        bundleId: 'l2d_demo',
        modelJsonUrl: '/uploads/live2d/l2d_demo/hero.model3.json',
        moc3Url: '/uploads/live2d/l2d_demo/hero.moc3',
        posterUrl: '/uploads/live2d/l2d_demo/preview.png',
        moc3Version: 4,
        moc3VersionLabel: 'Cubism 4.2',
        motions: ['Idle', 'TapBody'],
        expressions: ['smile'],
        scale: 1.2,
        offsetY: -0.1,
      );

      const card = CharacterCardModel(
        id: 'char_l2d',
        name: '星绘',
        title: '观测室主理人',
        tagline: '你好',
        tags: ['自建'],
        openingMessage: '欢迎',
        themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
        accentColor: Color(0xFFFB7299),
        lorebookCount: 1,
        lastMessagePreview: '你好',
        lastActiveLabel: '刚刚',
        isCustom: true,
        portraitAssetOrUrl: '/uploads/live2d/l2d_demo/hero.model3.json',
        portraitType: PortraitMediaType.live2d,
        portraitMeta: l2dMeta,
      );

      expect(card.effectivePortraitType, PortraitMediaType.live2d);
      expect(card.dynamicBadgeLabel, 'Live2D');
      expect(
        card.avatarPortraitSource,
        contains('/uploads/live2d/l2d_demo/preview.png'),
      );

      final playerUrl = l2dMeta.buildLive2dPlayerUrl(
        card.portraitAssetOrUrl,
        playerId: 'p1',
      );
      expect(playerUrl, contains('/api/portraits/live2d/player'));
      expect(playerUrl, contains('scale=1.20'));
      expect(playerUrl, contains('playerId=p1'));

      // 无封面图的 MP4 角色头像应安全返回 null（交由头像组件展示默认回退，避免 Image.network 加载 mp4）
      const mp4Card = CharacterCardModel(
        id: 'char_mp4',
        name: '风吟',
        title: '风车酒馆',
        tagline: '你好',
        tags: ['自建'],
        openingMessage: '欢迎',
        themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
        accentColor: Color(0xFFFB7299),
        lorebookCount: 1,
        lastMessagePreview: '你好',
        lastActiveLabel: '刚刚',
        isCustom: true,
        portraitAssetOrUrl: '/uploads/portraits/idle.mp4',
        portraitType: PortraitMediaType.video,
        portraitMeta: PortraitMediaMeta(
          mediaUrl: '/uploads/portraits/idle.mp4',
          format: 'mp4',
        ),
      );
      expect(mp4Card.dynamicBadgeLabel, '循环 MP4');
      expect(mp4Card.avatarPortraitSource, isNull);
    });
  });

  testWidgets('角色工坊立绘处展示 WebP/GIF/MP4 与 Live2D 导入入口并支持接入模型直链',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: const CreateTavernScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 验证立绘区域具备循环动态立绘和真 Live2D 两个导入按钮
    expect(find.byKey(const Key('import_dynamic_portrait_button')), findsOneWidget);
    expect(find.byKey(const Key('import_live2d_portrait_button')), findsOneWidget);

    // 向上滚动表单让 Live2D 导入按钮处于视口中部（避开底部固定确认按钮）
    await tester.drag(find.byType(ListView).first, const Offset(0, -260));
    await tester.pumpAndSettle();

    // 打开 Live2D 导入弹窗并通过直链接入 .model3.json
    await tester.tap(find.byKey(const Key('import_live2d_portrait_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sheet_pick_live2d_zip_button')), findsOneWidget);
    expect(find.byKey(const Key('sheet_pick_live2d_files_button')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('sheet_live2d_url_field')),
      'https://cdn.example.com/models/aria.model3.json',
    );
    await tester.tap(find.byKey(const Key('sheet_apply_live2d_url_button')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const Key('sheet_confirm_portrait_button')),
    );
    await tester.tap(find.byKey(const Key('sheet_confirm_portrait_button')));
    await tester.pumpAndSettle();

    // 确认已回填 Live2D 状态与实时预览角标
    expect(find.textContaining('当前已启用：Live2D'), findsOneWidget);
    // 滚回顶部校验海报实时预览中的 Live2D 角标
    await tester.drag(find.byType(ListView).first, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.text('Live2D'), findsOneWidget);
  });

  testWidgets('手机窄屏与大字号下书架动态立绘卡片顶栏不溢出且更多按钮完整可见',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(characterListProvider.notifier).addCustomTavern(
          const CharacterCardModel(
            id: 'custom_webp_narrow',
            name: '白露·绯羽',
            title: '现代狐娘',
            tagline: '樱花飘落的午后……',
            tags: ['自建'],
            openingMessage: '你好',
            themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
            accentColor: Color(0xFFFB7299),
            lorebookCount: 2,
            lastMessagePreview: '你好',
            lastActiveLabel: '云端自建',
            isCustom: true,
            portraitAssetOrUrl: 'https://cdn.example.com/idle.webp',
            portraitType: PortraitMediaType.animatedImage,
            portraitMeta: PortraitMediaMeta(
              mediaUrl: 'https://cdn.example.com/idle.webp',
              format: 'webp',
            ),
          ),
        );
    await container.read(characterListProvider.notifier).addCustomTavern(
          const CharacterCardModel(
            id: 'custom_mp4_narrow',
            name: '温如玉',
            title: '温婉古书店店主',
            tagline: '淅淅沥沥的雨珠顺着木窗滑落……',
            tags: ['自建'],
            openingMessage: '欢迎光临',
            themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
            accentColor: Color(0xFFFB7299),
            lorebookCount: 2,
            lastMessagePreview: '欢迎光临',
            lastActiveLabel: '云端自建',
            isCustom: true,
            portraitAssetOrUrl: 'https://cdn.example.com/idle.mp4',
            portraitType: PortraitMediaType.video,
            portraitMeta: PortraitMediaMeta(
              mediaUrl: 'https://cdn.example.com/idle.mp4',
              format: 'mp4',
            ),
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.35),
            ),
            child: child!,
          ),
          home: const CharacterShelfScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('自建 · 可编辑'), findsWidgets);
    expect(find.text('循环 MP4'), findsOneWidget);
    expect(find.text('动态 WebP'), findsOneWidget);
    expect(find.text('云端自建'), findsNothing);

    final badgeRect = tester.getRect(find.text('循环 MP4'));
    final leftRect = tester.getRect(find.text('自建 · 可编辑').first);
    final moreRect = tester.getRect(find.byIcon(Icons.more_horiz_rounded).first);
    expect(leftRect.right, lessThan(badgeRect.left));
    expect(badgeRect.right, lessThan(moreRect.left));
    expect(moreRect.right, lessThanOrEqualTo(320));

    // 打开左侧个人中心抽屉，验证无边框一体化个人信息区与快捷更换头图按钮在窄屏大字号下同样零溢出
    await tester.tap(find.byKey(const Key('open_left_drawer_avatar')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('drawer_custom_banner_button')), findsOneWidget);
    expect(find.text('切换账号'), findsOneWidget);

    // 关闭抽屉并切换到「装扮」页，验证单行紧凑分类筛选栏与三列自定义背景入口零溢出
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('装扮'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final filterBarRect =
        tester.getRect(find.byKey(const Key('theme_category_filter_bar')));
    expect(filterBarRect.height, lessThanOrEqualTo(44));
    expect(find.text('首页背景'), findsOneWidget);
    expect(find.text('侧边头图'), findsOneWidget);
    expect(find.text('聊天背景'), findsOneWidget);
  });

  testWidgets('樱粉潮流主题启用动态 WebP 且自定义首页/侧边栏/聊天室背景均支持动态格式与元数据',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    expect(
      TavernThemePreset.bilibiliSakura.bannerAsset,
      'assets/portraits/sakura_banner.webp',
    );
    expect(
      PortraitMediaTypeExt.inferFromUrl(
        TavernThemePreset.bilibiliSakura.bannerAsset,
      ),
      PortraitMediaType.animatedImage,
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(uiPreferencesProvider.notifier);

    notifier.setCustomHomeBackground(
      'https://cdn.example.com/home_loop.mp4',
      meta: const {'format': 'mp4', 'loop': true, 'muted': true},
    );
    notifier.setCustomDrawerBanner(
      'https://cdn.example.com/drawer_l2d.model3.json',
      meta: const {'scale': 1.25, 'offsetY': -0.15},
    );
    notifier.setCustomChatBackground(
      'https://cdn.example.com/chat_anim.webp',
      meta: const {'format': 'webp', 'animated': true, 'loop': true},
    );

    final prefs = container.read(uiPreferencesProvider);
    expect(prefs.hasAnyCustomBackground, isTrue);
    expect(prefs.backgroundMetaByKey['home']?['format'], 'mp4');
    expect(prefs.backgroundMetaByKey['drawer']?['scale'], 1.25);
    expect(prefs.resolveChatBackgroundMeta('any_char')?['format'], 'webp');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showCustomBackgroundSheet(
                    ctx,
                    initialScope: CustomBackgroundScope.home,
                  ),
                  child: const Text('打开背景配置'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开背景配置'));
    await tester.pumpAndSettle();

    expect(find.text('首页背景'), findsOneWidget);
    expect(find.text('侧边栏头图'), findsOneWidget);
    expect(find.text('全部聊天室'), findsOneWidget);
    expect(find.text('循环 MP4'), findsOneWidget);

    await tester.tap(find.text('侧边栏头图'));
    await tester.pumpAndSettle();
    expect(find.text('Live2D'), findsOneWidget);

    await tester.tap(find.text('全部恢复默认'));
    await tester.pumpAndSettle();
    expect(container.read(uiPreferencesProvider).hasAnyCustomBackground, isFalse);
    expect(container.read(uiPreferencesProvider).backgroundMetaByKey, isEmpty);
  });
}
