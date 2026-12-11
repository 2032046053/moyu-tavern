import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/chat/presentation/widgets/status_bar_card.dart';
import 'package:tavern_app/features/settings/presentation/font_picker_sheet.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_library_view.dart';

void main() {
  group('三端 10 款精选字体与桌面端精细字号回归测试', () {
    test('10 款字体元数据、云端 ID、回退字体链与存储键值解析完整无缺', () {
      expect(TavernFontPreset.values.length, 10);

      final cloudIds = <String>{};
      for (final preset in TavernFontPreset.values) {
        expect(preset.label.trim(), isNotEmpty);
        expect(preset.badge.trim(), isNotEmpty);
        expect(preset.description.trim(), isNotEmpty);
        expect(preset.samplePreview.trim(), isNotEmpty);
        expect(preset.resolveFallbackFamilies(), isNotEmpty);

        // 通过枚举名或 cloudId 均可精准还原
        expect(TavernFontPresetMeta.fromStorageKey(preset.name), preset);
        if (preset.isCloudFont) {
          expect(preset.cloudId, isNotNull);
          expect(preset.registeredFamily, 'MoyuFont_${preset.cloudId}');
          expect(cloudIds.add(preset.cloudId!), isTrue);
          expect(
            TavernFontPresetMeta.fromStorageKey(preset.cloudId),
            preset,
          );
        } else {
          expect(preset, TavernFontPreset.systemDefault);
          expect(preset.cloudId, isNull);
          expect(preset.registeredFamily, isNull);
        }
      }
      expect(cloudIds.length, 9);
      expect(
        TavernFontPresetMeta.fromStorageKey('unknown_font'),
        TavernFontPreset.systemDefault,
      );
      expect(
        TavernFontPresetMeta.fromStorageKey(null),
        TavernFontPreset.systemDefault,
      );
    });

    test('buildTavernTheme 在 Windows 与 Android 端准确注入选定字体与系统近似回退链', () {
      // 1. Windows 端：默认清透保留 Segoe UI Variable + Microsoft YaHei UI
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final winDefault = buildTavernTheme(
          TavernThemePreset.starlightOracle,
          fontPreset: TavernFontPreset.systemDefault,
        );
        expect(winDefault.textTheme.bodyMedium?.fontFamily, 'Segoe UI Variable');
        expect(
          winDefault.textTheme.bodyMedium?.fontFamilyFallback,
          contains('Microsoft YaHei UI'),
        );

        // 切换霞鹜文楷：注册字体族 + KaiTi 瞬时过渡回退
        final winWenkai = buildTavernTheme(
          TavernThemePreset.bilibiliSakura,
          fontPreset: TavernFontPreset.lxgwWenKai,
        );
        expect(
          winWenkai.textTheme.bodyMedium?.fontFamily,
          'MoyuFont_lxgw_wenkai',
        );
        expect(
          winWenkai.textTheme.bodyMedium?.fontFamilyFallback,
          containsAll(['KaiTi', 'Microsoft YaHei UI']),
        );

        // 切换赛博等宽：注册字体族 + Cascadia Mono 回退
        final winMono = buildTavernTheme(
          TavernThemePreset.cyberNeon,
          fontPreset: TavernFontPreset.monoCyber,
        );
        expect(
          winMono.textTheme.bodyMedium?.fontFamily,
          'MoyuFont_jetbrains_mono',
        );
        expect(
          winMono.textTheme.bodyMedium?.fontFamilyFallback,
          contains('Cascadia Mono'),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }

      // 2. Android 端：同样准确注入选定云端字体与跨端回退链
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final androidSong = buildTavernTheme(
          TavernThemePreset.starlightOracle,
          fontPreset: TavernFontPreset.notoSerif,
        );
        expect(
          androidSong.textTheme.bodyMedium?.fontFamily,
          'MoyuFont_noto_serif_sc',
        );
        expect(
          androidSong.textTheme.bodyMedium?.fontFamilyFallback,
          contains('Noto Serif CJK SC'),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('UiPreferencesNotifier 完整持久化字体、字号（上限 22.0）与阅读模式并在重开后还原', () async {
      SharedPreferences.setMockInitialValues({});
      final container1 = ProviderContainer();
      addTearDown(container1.dispose);

      // 触发初始构建
      expect(
        container1.read(uiPreferencesProvider).fontPreset,
        TavernFontPreset.systemDefault,
      );

      final notifier1 = container1.read(uiPreferencesProvider.notifier);
      notifier1.setFontPreset(TavernFontPreset.maShanZheng);
      notifier1.setFontSize(21.5);
      notifier1.setReadingMode(ReadingMode.immersive);

      // 校验立即生效且支持放大到 22.0 上限
      expect(
        container1.read(uiPreferencesProvider).fontPreset,
        TavernFontPreset.maShanZheng,
      );
      expect(container1.read(uiPreferencesProvider).fontSize, 21.5);
      expect(
        container1.read(uiPreferencesProvider).readingMode,
        ReadingMode.immersive,
      );

      // 等待异步写入 SharedPreferences 完成
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 模拟冷启动重建 ProviderContainer
      final container2 = ProviderContainer();
      addTearDown(container2.dispose);
      container2.read(uiPreferencesProvider);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final restored = container2.read(uiPreferencesProvider);
      expect(restored.fontPreset, TavernFontPreset.maShanZheng);
      expect(restored.fontSize, 21.5);
      expect(restored.readingMode, ReadingMode.immersive);
    });

    testWidgets('桌面端（1440×900）支持侧栏快切芯片并弹出居中「字体工坊」对话框切换全部 10 款字体',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              final prefs = ref.watch(uiPreferencesProvider);
              return MaterialApp(
                theme: buildTavernTheme(
                  prefs.preset,
                  fontPreset: prefs.fontPreset,
                ),
                home: const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(20),
                    child: SizedBox(
                      width: 310,
                      child: TavernFontQuickSection(
                        accentColor: Color(0xFFFF6B9D),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('chat_drawer_font_quick_section')),
        findsOneWidget,
      );
      expect(find.text('全部 10 款 ›'), findsOneWidget);

      // 点击快切芯片切换为霞鹜文楷
      await tester.tap(find.byKey(const Key('quick_font_chip_lxgwWenKai')));
      await tester.pumpAndSettle();
      expect(
        capturedRef.read(uiPreferencesProvider).fontPreset,
        TavernFontPreset.lxgwWenKai,
      );

      // 点击「全部 10 款 ›」打开桌面端居中对话框
      await tester.tap(find.byKey(const Key('open_font_studio_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('tavern_font_studio_dialog')), findsOneWidget);
      expect(
        find.byKey(const Key('tavern_font_inline_selector')),
        findsOneWidget,
      );

      // 验证全部 10 款卡片都渲染出来，滚动并点击芝芒行书
      final targetCard = find.byKey(const Key('font_preset_card_zhiMangXing'));
      await tester.ensureVisible(targetCard);
      await tester.tap(targetCard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        capturedRef.read(uiPreferencesProvider).fontPreset,
        TavernFontPreset.zhiMangXing,
      );
      expect(find.text('使用中'), findsOneWidget);
    });

    testWidgets('移动端（390×844）点击「全部 10 款 ›」弹出底部圆角字体工坊抽屉且零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              final prefs = ref.watch(uiPreferencesProvider);
              return MaterialApp(
                theme: buildTavernTheme(
                  prefs.preset,
                  fontPreset: prefs.fontPreset,
                ),
                home: const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(16),
                    child: TavernFontQuickSection(
                      accentColor: Color(0xFFFF6B9D),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open_font_studio_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('tavern_font_studio_sheet')), findsOneWidget);

      final kuaileCard = find.byKey(const Key('font_preset_card_zcoolKuaiLe'));
      await tester.ensureVisible(kuaileCard);
      await tester.tap(kuaileCard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        capturedRef.read(uiPreferencesProvider).fontPreset,
        TavernFontPreset.zcoolKuaiLe,
      );
    });

    testWidgets('桌面端聊天室关键细节字号（气泡角色名、状态栏、快捷输入芯片）全部舒适放大无过小细字',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final msg = ChatMessage(
        id: 'm1',
        role: MessageRole.assistant,
        branches: const ['「今晚的雨声很温柔呢。」'],
        statusData: const CharacterStatusData(
          timeText: '23:12',
          location: '江梨的电竞卧室',
          mood: '温柔微赧',
          affinity: 71,
          innerThought: '他靠得好近……',
        ),
        createdAt: DateTime(2026, 12, 11, 23, 12),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        ChatMessageItem(
                          message: msg,
                          characterName: '江梨',
                          accentColor: const Color(0xFFFF6B9D),
                          isLatestAssistant: true,
                          prefs: const UiPreferences(),
                          onSwipeBranch: (_) {},
                          onRegenerate: () {},
                          onEdit: (_) {},
                          onDelete: () {},
                        ),
                        StatusBarCard(
                          status: msg.statusData!,
                          accentColor: const Color(0xFFFF6B9D),
                          blur: 10,
                        ),
                      ],
                    ),
                  ),
                  ChatInputBar(
                    isGenerating: false,
                    accentColor: const Color(0xFFFF6B9D),
                    blur: 10,
                    onSend: (_) {},
                    onSendVoice: (_, __) {},
                    onStop: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 1. 发言者角色名（红框 #2）桌面端 >= 14.0
      final speakerNameWidget = tester.widget<Text>(find.text('江梨').first);
      expect(speakerNameWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(14.0));

      // 2. 状态栏位置与好感数值桌面端 >= 12.0
      final locationWidget =
          tester.widget<Text>(find.text('江梨的电竞卧室').first);
      expect(locationWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(12.4));
      final affinityWidget = tester.widget<Text>(find.text('71').first);
      expect(affinityWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(12.0));

      // 3. 输入栏快捷芯片桌面端 >= 12.5
      final chipWidget = tester.widget<Text>(find.text('*动作*'));
      expect(chipWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(12.5));
    });

    testWidgets('桌面端（1440×900）世界书库一体化控制台、精装满高书卡、排序筛选与居中书志弹窗全程零溢出',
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
            home: const Scaffold(
              body: WorldbookLibraryView(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 一体化桌面书库控制台 + 兼容单行分段轨高度 <= 44 + 多列网格
      expect(find.byKey(const Key('desktop_worldbook_console')), findsOneWidget);
      final filterRect =
          tester.getRect(find.byKey(const Key('worldbook_filter_bar')));
      expect(filterRect.height, lessThanOrEqualTo(44));
      expect(find.byKey(const Key('worldbook_multi_grid')), findsOneWidget);
      expect(find.byKey(const Key('worldbook_sort_btn')), findsOneWidget);

      // 切换排序模式不溢出
      await tester.tap(find.byKey(const Key('worldbook_sort_btn')));
      await tester.pumpAndSettle();
      expect(find.text('热门领取'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 点击卡片弹出桌面居中高定琉璃书志弹窗
      await tester.tap(find.byType(InkWell).at(2));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
