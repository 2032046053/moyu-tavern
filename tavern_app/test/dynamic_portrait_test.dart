import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_screen.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';
import 'package:tavern_app/features/characters/presentation/create_tavern_screen.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/settings/presentation/app_settings_screen.dart';
import 'package:tavern_app/features/settings/presentation/custom_background_sheet.dart';
import 'package:tavern_app/features/wallet/presentation/wallet_screen.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_controller.dart';
import 'package:tavern_app/shared/widgets/dynamic_portrait_platform.dart';
import 'package:tavern_app/shared/widgets/tavern_portrait_image.dart';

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

    // 关闭抽屉并切换到「世界书库」页，验证单行筛选胶囊、动态封面角标与零溢出
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('世界书库'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final wbFilterRect =
        tester.getRect(find.byKey(const Key('worldbook_filter_bar')));
    expect(wbFilterRect.height, lessThanOrEqualTo(44));
    expect(find.text('动态'), findsWidgets);

    // 切换到「装扮」页，验证单行紧凑分类筛选栏与三列自定义背景入口零溢出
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

  testWidgets('星野奏接入动态 WebP、旧背景自动迁移，且系统关闭过渡动画时动态立绘仍正常播放',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({
      'moyu_custom_home_bg': 'assets/portraits/sakura_banner.jpg',
      'moyu_custom_drawer_banner': 'assets/portraits/sakura_banner.webp',
      'moyu_custom_chat_bg': TavernPortraitImage.sakuraBanner,
      'moyu_custom_chat_bg_map':
          '{"char_hoshino_kanade":"assets/portraits/sakura_banner.webp"}',
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);

    // 1. 校验旧自定义背景 sakura_banner.jpg 自动迁移为动态 WebP
    container.read(uiPreferencesProvider);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    final prefs = container.read(uiPreferencesProvider);
    expect(prefs.customHomeBackgroundUrl, TavernPortraitImage.sakuraBannerAnimated);
    expect(prefs.customDrawerBannerUrl, TavernPortraitImage.sakuraBannerAnimated);
    expect(prefs.customChatBackgroundUrl, TavernPortraitImage.sakuraBannerAnimated);
    expect(
      prefs.chatBackgroundByCharacter['char_hoshino_kanade'],
      TavernPortraitImage.sakuraBannerAnimated,
    );

    // 2. 校验默认世界书「音律联觉」与「星野 奏」均已升级为动态 WebP 且保留静态头像封面
    final lib = container.read(worldbookLibraryProvider);
    final sakuraBook = lib.catalog.firstWhere((b) => b.id == 'wb_sakura_live');
    expect(sakuraBook.coverAsset, TavernPortraitImage.sakuraBannerAnimated);
    expect(
      sakuraBook.bundledCharacter?.portraitAssetOrUrl,
      TavernPortraitImage.sakuraBannerAnimated,
    );
    expect(
      sakuraBook.bundledCharacter?.effectivePortraitType,
      PortraitMediaType.animatedImage,
    );
    expect(
      sakuraBook.bundledCharacter?.avatarPortraitSource,
      TavernPortraitImage.sakuraBanner,
    );

    // 3. 校验云端历史角色 JSON（sakura_banner.jpg）自动归一化为动态 WebP
    final migratedChar = CharacterListNotifier.fromServerJson(const {
      'id': 'char_hoshino_kanade',
      'name': '星野 奏',
      'title': '回声地下室 · 草莓汽水主唱',
      'portraitUrl': 'assets/portraits/sakura_banner.jpg',
      'portraitType': 'image',
    });
    expect(
      migratedChar.portraitAssetOrUrl,
      TavernPortraitImage.sakuraBannerAnimated,
    );
    expect(migratedChar.effectivePortraitType, PortraitMediaType.animatedImage);
    expect(migratedChar.dynamicBadgeLabel, '动态 WebP');
    expect(migratedChar.avatarPortraitSource, TavernPortraitImage.sakuraBanner);

    // 4. 模拟 Android 开启「移除动画 / 过渡动画缩放=0」（disableAnimations: true）
    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(
          body: SizedBox(
            width: 200,
            height: 280,
            child: TavernPortraitImage(
              source: TavernPortraitImage.sakuraBannerAnimated,
            ),
          ),
        ),
      ),
    );
    final innerImageFinder = find.byType(Image);
    expect(innerImageFinder, findsOneWidget);
    final innerMq = MediaQuery.of(tester.element(innerImageFinder));
    expect(innerMq.disableAnimations, isFalse);
  });

  testWidgets('窄屏大字号下登录/设置/钱包/聊天页均无布局溢出',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Widget wrapNarrow(Widget page) {
      return ProviderScope(
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.3),
            ),
            child: child!,
          ),
          home: page,
        ),
      );
    }

    // 登录与注册模式
    await tester.pumpWidget(wrapNarrow(const AuthScreen()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('注册新旅人'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 外观与全局设置页
    await tester.pumpWidget(wrapNarrow(const AppSettingsScreen()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 钱包页
    await tester.pumpWidget(wrapNarrow(const WalletScreen()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 聊天页（默认内置第一个角色）
    final tempContainer = ProviderContainer();
    addTearDown(tempContainer.dispose);
    final firstCharId = tempContainer.read(characterListProvider).first.id;
    await tester.pumpWidget(wrapNarrow(ChatScreen(characterId: firstCharId)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('樱粉潮流主题启用动态 WebP 且自定义首页/侧边栏/聊天室背景均支持动态格式与元数据',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    expect(
      TavernThemePreset.bilibiliSakura.bannerAsset,
      TavernPortraitImage.sakuraBannerAnimated,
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

  testWidgets('导入自定义立绘后角色头像自动裁切为对应立绘，视频/动图/Live2D 头像均支持动态播放且不回退初始头像',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});

    // 1. MP4 循环视频立绘（无静态封面）：avatarMediaSource 指向视频直链，头像使用圆形视频播放器且不出现 defaultUserAvatar
    const mp4Char = CharacterCardModel(
      id: 'char_victoria_mp4',
      name: '维多利亚·阿什福德',
      title: '自定义视频角色',
      tagline: '你好',
      tags: ['自建'],
      openingMessage: '你好',
      themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
      accentColor: Color(0xFFFB7299),
      lorebookCount: 0,
      lastMessagePreview: '你好',
      lastActiveLabel: '刚刚',
      isCustom: true,
      portraitAssetOrUrl: '/uploads/portraits/victoria.mp4',
      portraitType: PortraitMediaType.video,
      portraitMeta: PortraitMediaMeta(
        mediaUrl: '/uploads/portraits/victoria.mp4',
        format: 'mp4',
      ),
    );
    expect(mp4Char.avatarMediaSource, contains('/uploads/portraits/victoria.mp4'));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: TavernUserAvatar(
              source: mp4Char.avatarMediaSource,
              portraitType: mp4Char.effectivePortraitType,
              portraitMeta: mp4Char.portraitMeta,
              useDefaultUserAvatarFallback: false,
              fallbackText: mp4Char.name,
              accentColor: mp4Char.accentColor,
              radius: 24,
            ),
          ),
        ),
      ),
    );

    final videoFinder = find.byType(PlatformLoopingVideoView);
    expect(videoFinder, findsOneWidget);
    final videoWidget = tester.widget<PlatformLoopingVideoView>(videoFinder);
    expect(videoWidget.circular, isTrue);
    expect(videoWidget.url, contains('/uploads/portraits/victoria.mp4'));
    expect(videoWidget.alignment.y, lessThan(0));
    // 确认不会误渲染默认的初始男生头像资源
    for (final img in tester.widgetList<Image>(find.byType(Image))) {
      final provider = img.image;
      if (provider is AssetImage) {
        expect(provider.assetName, isNot(TavernPortraitImage.defaultUserAvatar));
      }
    }

    // 2. 动态 WebP 立绘头像：正常模式保留完整动态渲染，系统开启减少动效偏好（P0-6）时尊重系统设置不强行覆写
    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(
          body: Center(
            child: TavernUserAvatar(
              source: TavernPortraitImage.sakuraBannerAnimated,
              portraitType: PortraitMediaType.animatedImage,
              useDefaultUserAvatarFallback: false,
              fallbackText: '星野奏',
              accentColor: Color(0xFFFB7299),
              radius: 24,
            ),
          ),
        ),
      ),
    );
    final webpImgFinder = find.byType(Image);
    expect(webpImgFinder, findsOneWidget);
    final webpImg = tester.widget<Image>(webpImgFinder);
    expect((webpImg.image as AssetImage).assetName, TavernPortraitImage.sakuraBannerAnimated);
    expect(MediaQuery.of(tester.element(webpImgFinder)).disableAnimations, isTrue);

    // 3. Live2D 立绘头像：渲染非交互圆形 Live2D 视图
    const l2dMeta = PortraitMediaMeta(
      bundleId: 'l2d_av_demo',
      modelJsonUrl: '/uploads/live2d/l2d_av_demo/hero.model3.json',
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: TavernUserAvatar(
              source: '/uploads/live2d/l2d_av_demo/hero.model3.json',
              portraitType: PortraitMediaType.live2d,
              portraitMeta: l2dMeta,
              useDefaultUserAvatarFallback: false,
              fallbackText: '星绘',
              accentColor: Color(0xFFFB7299),
              radius: 24,
            ),
          ),
        ),
      ),
    );
    final l2dFinder = find.byType(PlatformLive2dView);
    expect(l2dFinder, findsOneWidget);
    final l2dWidget = tester.widget<PlatformLive2dView>(l2dFinder);
    expect(l2dWidget.circular, isTrue);
    expect(l2dWidget.interactive, isFalse);
  });
}
