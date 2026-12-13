import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/chat/presentation/widgets/rich_rp_text.dart';
import 'package:tavern_app/features/chat/presentation/widgets/status_bar_card.dart';
import 'package:tavern_app/features/settings/presentation/font_picker_sheet.dart';
import 'package:tavern_app/features/settings/presentation/rp_typography_studio.dart';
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

    test('RichRpText 精准区分正文/对话/内心旁白，修复括号星号割裂并排除 ((OOC))', () {
      const sample =
          '她耳根通红。\n'
          '{白露·绯羽}「先帮我把今天打结的尾毛顺开……顺完以后，你要是还想继续刚才没说完的话，本尊、本尊就勉强听一听。」\n'
          '(白露·绯羽：*反正刚才他都说了想要我……现在解开带子，应该不算本尊太急切吧？*)\n'
          '（白露·绯羽：不过他的眼神怎么一直盯着袜口看啊，真是的……）\n'
          '((OOC: 加快剧情进度))';

      final tokens = RichRpText.tokenizeProse(sample);

      // 整句长对话完整保持为一个 dialogue token，绝不被标点/省略号切碎
      final dialogues =
          tokens.where((t) => t.kind == RpProseTokenKind.dialogue).toList();
      expect(dialogues.length, 1);
      expect(dialogues.first.text, contains('顺完以后'));
      expect(dialogues.first.text, contains('本尊、本尊就勉强听一听'));

      // 两种括号内心旁白（带星号 & 不带星号）均整句统一识别为 thought，且剥离内部星号
      final thoughts =
          tokens.where((t) => t.kind == RpProseTokenKind.thought).toList();
      expect(thoughts.length, 2);
      expect(
        thoughts[0].text,
        '(白露·绯羽：反正刚才他都说了想要我……现在解开带子，应该不算本尊太急切吧？)',
      );
      expect(thoughts[0].text, isNot(contains('*')));
      expect(
        thoughts[1].text,
        '（白露·绯羽：不过他的眼神怎么一直盯着袜口看啊，真是的……）',
      );

      // ((OOC)) 不被误判为内心旁白
      expect(
        thoughts.any((t) => t.text.contains('OOC')),
        isFalse,
      );
    });

    test('单星号包裹的叙述正文绝不被误判为斜体内心旁白，且保留内部对话/重点/括号内心识别', () {
      const sample =
          '*清晨的阳光透过薄纱窗帘洒进卧室，细碎的金色光斑落在柔软的被褥上。*\n\n'
          '*听到你这一声「早上好」，原本正把半张脸埋在枕头里睡得正香的白露·绯羽，头顶那对雪白的大狐耳先是迷迷糊糊地抖了两下。*\n\n'
          '「唔……早上好呀，本尊的专属灵气充电宝。」\n\n'
          '*她抬起手背揉了揉惺忪的睡眼，眼中闪过一丝**温柔**的光。*\n\n'
          '*(白露·绯羽：反正刚才他都说了想要我……)*\n'
          '（真是的，怎么一大早就心跳加速了……）\n'
          '(OOC: 稍微放慢节奏)\n'
          '2 * 3 * 4 = 24';

      final tokens = RichRpText.tokenizeProse(sample);

      // 普通星号段落全部归为正文 prose，绝不出现裸露星号误判成 thought
      final proseJoined = tokens
          .where((t) => t.kind == RpProseTokenKind.prose)
          .map((t) => t.text)
          .join();
      expect(proseJoined, contains('清晨的阳光透过薄纱窗帘洒进卧室'));
      expect(proseJoined, contains('听到你这一声'));
      expect(proseJoined, contains('头顶那对雪白的大狐耳'));
      expect(proseJoined, contains('她抬起手背揉了揉惺忪的睡眼'));
      expect(proseJoined, contains('2 * 3 * 4 = 24'));
      expect(proseJoined, contains('(OOC: 稍微放慢节奏)'));

      // 被单星号包裹段落里的「早上好」与独立台词均完整识别为 dialogue
      final dialogues =
          tokens.where((t) => t.kind == RpProseTokenKind.dialogue).toList();
      expect(dialogues.map((d) => d.text).toList(), [
        '「早上好」',
        '「唔……早上好呀，本尊的专属灵气充电宝。」',
      ]);

      // 嵌套双星号 **温柔** 保持 emphasis
      final emphases =
          tokens.where((t) => t.kind == RpProseTokenKind.emphasis).toList();
      expect(emphases.map((e) => e.text).toList(), ['温柔']);

      // 只有括号内心旁白被识别为 thought（不含正文段落、不含 OOC）
      final thoughts =
          tokens.where((t) => t.kind == RpProseTokenKind.thought).toList();
      expect(thoughts.map((t) => t.text).toList(), [
        '(白露·绯羽：反正刚才他都说了想要我……)',
        '（真是的，怎么一大早就心跳加速了……）',
      ]);
    });

    testWidgets('单星号包裹的正文渲染为正体且内嵌台词保持对话高亮，仅括号内心保持斜体',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: RichRpText(
                text: '*听到你这一声「早上好」，她揉了揉惺忪的睡眼。*\n(白露·绯羽：真暖和啊……)',
                fontSize: 15.5,
                lineHeight: 1.65,
                isStreaming: false,
                globalFontPreset: TavernFontPreset.systemDefault,
                proseStyle: RpTextStyleConfig.defaultProse,
                dialogueStyle: RpTextStyleConfig.defaultDialogue,
                thoughtStyle: RpTextStyleConfig.defaultThought,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final richText = tester.widget<Text>(find.byType(Text).first);
      final rootSpan = richText.textSpan! as TextSpan;
      final children = rootSpan.children!.cast<TextSpan>();

      expect(children.length, 4);
      // 0: 正文（正体）
      expect(children[0].text, '听到你这一声');
      expect(children[0].style?.fontStyle, FontStyle.normal);
      // 1: 嵌在星号段里的台词（正体、半粗对话色）
      expect(children[1].text, '「早上好」');
      expect(children[1].style?.fontStyle, FontStyle.normal);
      expect(children[1].style?.fontWeight, FontWeight.w600);
      // 2: 后续正文（正体）
      expect(children[2].text, '，她揉了揉惺忪的睡眼。\n');
      expect(children[2].style?.fontStyle, FontStyle.normal);
      // 3: 括号内心旁白（斜体）
      expect(children[3].text, '(白露·绯羽：真暖和啊……)');
      expect(children[3].style?.fontStyle, FontStyle.italic);
    });

    testWidgets('正文 / 人物对话 / 内心旁白 三套样式完全分开渲染、Windows 单族防粗细分裂且完整持久化',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const proseCustom = RpTextStyleConfig(
        fontPreset: TavernFontPreset.notoSerif,
        colorValue: 0xFF23252C,
        weight: RpFontWeightOption.regular,
        fontSize: 15.0,
        italic: false,
      );
      const dialogueCustom = RpTextStyleConfig(
        fontPreset: TavernFontPreset.lxgwWenKai,
        colorValue: 0xFFE11D48,
        weight: RpFontWeightOption.bold,
        fontSize: 18.5,
        italic: false,
      );
      const thoughtCustom = RpTextStyleConfig(
        fontPreset: TavernFontPreset.longCang,
        colorValue: 0xFF7C3AED,
        weight: RpFontWeightOption.light,
        fontSize: 14.0,
        italic: true,
      );

      // 1. 验证 Windows 默认清透正文主族锁定 Microsoft YaHei UI + zh-CN，对话默认 w600 绝不触发中日分裂
      final winTokens = buildTavernTheme(TavernThemePreset.bilibiliSakura)
          .extension<TavernThemeTokens>()!;
      final defaultDialogueResolved =
          RpTextStyleConfig.defaultDialogue.resolveTextStyle(
        role: RpTextRole.dialogue,
        tokens: winTokens,
        globalFontPreset: TavernFontPreset.systemDefault,
        lineHeight: 1.68,
      );
      expect(defaultDialogueResolved.fontFamily, 'Microsoft YaHei UI');
      expect(defaultDialogueResolved.locale, const Locale('zh', 'CN'));
      expect(defaultDialogueResolved.fontWeight, FontWeight.w600);

      // 2. 验证三套独立配置在 RichRpText 中彻底分开渲染互不相同
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: const Scaffold(
              body: RichRpText(
                text: '她抬眸看你。「今晚别走。」(白露：*心跳好快*)',
                fontSize: 15.0,
                lineHeight: 1.65,
                isStreaming: false,
                globalFontPreset: TavernFontPreset.systemDefault,
                proseStyle: proseCustom,
                dialogueStyle: dialogueCustom,
                thoughtStyle: thoughtCustom,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final richText = tester.widget<Text>(find.byType(Text).first);
      expect(richText.locale, const Locale('zh', 'CN'));
      final rootSpan = richText.textSpan! as TextSpan;
      final children = rootSpan.children!.cast<TextSpan>();
      expect(children.length, 3);

      // 正文
      expect(children[0].style?.fontFamily, 'MoyuFont_noto_serif_sc');
      expect(children[0].style?.color, const Color(0xFF23252C));
      expect(children[0].style?.fontWeight, FontWeight.w400);
      expect(children[0].style?.fontSize, 15.0);
      expect(children[0].style?.fontStyle, FontStyle.normal);

      // 对话
      expect(children[1].style?.fontFamily, 'MoyuFont_lxgw_wenkai');
      expect(children[1].style?.color, const Color(0xFFE11D48));
      expect(children[1].style?.fontWeight, FontWeight.w700);
      expect(children[1].style?.fontSize, 18.5);
      expect(children[1].style?.fontStyle, FontStyle.normal);

      // 内心旁白
      expect(children[2].style?.fontFamily, 'MoyuFont_long_cang');
      expect(children[2].style?.color, const Color(0xFF7C3AED));
      expect(children[2].style?.fontWeight, FontWeight.w300);
      expect(children[2].style?.fontSize, 14.0);
      expect(children[2].style?.fontStyle, FontStyle.italic);

      // 3. 验证持久化写入与重启恢复 + 一键恢复默认
      final c1 = ProviderContainer();
      addTearDown(c1.dispose);
      final n1 = c1.read(uiPreferencesProvider.notifier);
      n1.setProseStyle(proseCustom);
      n1.setDialogueStyle(dialogueCustom);
      n1.setThoughtStyle(thoughtCustom);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );

      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      c2.read(uiPreferencesProvider);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      final restored = c2.read(uiPreferencesProvider);
      expect(restored.proseStyle, proseCustom);
      expect(restored.dialogueStyle, dialogueCustom);
      expect(restored.thoughtStyle, thoughtCustom);

      c2.read(uiPreferencesProvider.notifier).resetRpTextStyles();
      expect(
        c2.read(uiPreferencesProvider).dialogueStyle,
        RpTextStyleConfig.defaultDialogue,
      );
    });

    testWidgets('三元排版工坊弹窗在桌面与手机端均可分别定制正文/对话/内心颜色粗细字号字体与风格且零溢出',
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
                      width: 320,
                      child: RpTypographyQuickCard(),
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
      expect(find.byKey(const Key('rp_typography_quick_card')), findsOneWidget);

      // 点击打开桌面端居中三元排版工坊对话框
      await tester.tap(find.byKey(const Key('open_rp_typography_studio_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('rp_typography_studio_dialog')),
        findsOneWidget,
      );

      // 1. 默认处于「人物对话」页：修改自定义 Hex 颜色 + 粗体 + 霞鹜文楷
      await tester.enterText(
        find.byKey(const Key('rp_color_hex_input')),
        '#0284C7',
      );
      await tester.tap(find.byKey(const Key('rp_color_hex_apply_btn')));
      await tester.tap(find.byKey(const Key('rp_weight_chip_dialogue_bold')));
      final dlgFontChip =
          find.byKey(const Key('rp_font_chip_dialogue_lxgwWenKai'));
      await tester.ensureVisible(dlgFontChip);
      await tester.tap(dlgFontChip);
      await tester.pumpAndSettle();

      expect(
        capturedRef.read(uiPreferencesProvider).dialogueStyle.colorValue,
        0xFF0284C7,
      );
      expect(
        capturedRef.read(uiPreferencesProvider).dialogueStyle.weight,
        RpFontWeightOption.bold,
      );
      expect(
        capturedRef.read(uiPreferencesProvider).dialogueStyle.fontPreset,
        TavernFontPreset.lxgwWenKai,
      );
      // 确认正文与内心旁白完全未受影响
      expect(
        capturedRef.read(uiPreferencesProvider).proseStyle.fontPreset,
        isNull,
      );

      // 2. 切到「内心旁白」标签，切为正体 + 龙藏手写，确认独立生效
      final thoughtTab = find.byKey(const Key('rp_role_tab_thought'));
      await tester.ensureVisible(thoughtTab);
      await tester.tap(thoughtTab);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('rp_style_normal_thought')));
      final thoughtFont =
          find.byKey(const Key('rp_font_chip_thought_longCang'));
      await tester.ensureVisible(thoughtFont);
      await tester.tap(thoughtFont);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(
        capturedRef.read(uiPreferencesProvider).thoughtStyle.italic,
        isFalse,
      );
      expect(
        capturedRef.read(uiPreferencesProvider).thoughtStyle.fontPreset,
        TavernFontPreset.longCang,
      );
      // 人物对话配置依然保持原样
      expect(
        capturedRef.read(uiPreferencesProvider).dialogueStyle.fontPreset,
        TavernFontPreset.lxgwWenKai,
      );
    });

    testWidgets('中文折叠标签 <状态栏> / <小剧场> 正常折叠且不暴露原始尖括号',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: const Scaffold(
            body: RichRpText(
              text: '清晨的阳光洒进酒馆。\n<状态栏>好感度：85</状态栏>\n<小剧场>隐藏番外</小剧场>',
              fontSize: 15,
              lineHeight: 1.7,
              isStreaming: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('<状态栏>'), findsNothing);
      expect(find.textContaining('<小剧场>'), findsNothing);
    });

    test('括号内含星号内心仅剥离成对格式星号，保留算式乘号', () {
      final tokens = RichRpText.tokenizeProse('（她：*等一下* 2*3）');
      expect(tokens.length, 1);
      expect(tokens.first.kind, RpProseTokenKind.thought);
      expect(tokens.first.text, '（她：等一下 2*3）');
    });
  });
}
