import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/platform/local_subscription_types.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/auth/presentation/auth_controller.dart';
import 'package:tavern_app/features/image_gen/domain/image_gen_models.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_controller.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_studio_widgets.dart';
import 'package:tavern_app/features/settings/presentation/model_hub_screen.dart';

void main() {
  group('剧情生图与提示词工坊（双通道 + 两段式写词 + CG展廊）测试', () {
    test('1. 本地流式清洗正确剥离已闭合与未闭合的 <img_prompt> 和 <status> 协议块', () {
      const full = '细雪落在廊檐，她微笑着望向你。\n'
          '<status>{"time":"22:30","location":"神社","mood":"温柔","affinity":85,"inner_thought":"好开心"}</status>\n'
          '<img_prompt>1girl, silver hair, fox ears, snowy shrine</img_prompt>';
      expect(
        stripPartialLocalStatusForDisplay(full),
        '细雪落在廊檐，她微笑着望向你。',
      );

      const streamingTail = '她把热茶递给你。\n<img_prompt>1girl, warm tea, candle';
      expect(
        stripPartialLocalStatusForDisplay(streamingTail),
        '她把热茶递给你。',
      );
    });

    testWidgets('2. 模型中心 Tab 3（剧情生图）在桌面端(1280×860)与窄屏手机(360×780)切换通道、模式并保存零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(authControllerProvider.notifier).enterAsGuest();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const ModelHubScreen(initialTab: 2),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('model_hub_tab_image_gen')), findsOneWidget);
      expect(find.byKey(const Key('image_gen_settings_panel')), findsOneWidget);

      // 切换为「自带生图 API」并填入自定义地址与模型
      await tester.tap(find.byKey(const Key('img_channel_custom_chip')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('img_custom_url_input')),
        'https://my-relay.example.com/v1',
      );
      await tester.enterText(
        find.byKey(const Key('img_custom_model_input')),
        'flux-pro-1.1',
      );

      // 切换为「正文隐藏 <img_prompt> 标签」模式
      await tester.ensureVisible(
        find.byKey(const Key('img_writer_mode_inline')),
      );
      await tester.tap(find.byKey(const Key('img_writer_mode_inline')));
      await tester.pumpAndSettle();

      // 保存配置（离线模式同步更新本地 provider 状态）
      await tester.ensureVisible(find.byKey(const Key('img_save_config_btn')));
      await tester.tap(find.byKey(const Key('img_save_config_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final savedCfg = container.read(imageGenControllerProvider).config;
      expect(savedCfg.channelMode, 'custom');
      expect(savedCfg.customBaseUrl, 'https://my-relay.example.com/v1');
      expect(savedCfg.customModel, 'flux-pro-1.1');
      expect(savedCfg.promptWriterMode, 'inline_tag');

      // 切到窄屏手机 360×780 复查 3 页签与生图配置面板零溢出
      tester.view.physicalSize = const Size(360, 780);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('model_hub_tab_image_gen')), findsOneWidget);
    });

    testWidgets('3. 两段式剧情插画创作弹窗在 360px 窄屏自动写词并融合角色固定外貌锚点零溢出',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    key: const Key('open_composer_btn'),
                    onPressed: () => showStoryIllustrationComposerSheet(
                      ctx,
                      chatId: '',
                      messageId: 'm_1',
                      characterId: 'char_fox',
                      characterName: '白露·绯羽',
                      accentColor: const Color(0xFFFB7299),
                      sceneText: '雪夜神社回廊下，她轻晃酒盏对你微笑。',
                      onIllustrationGenerated: (_) {},
                    ),
                    child: const Text('画插画'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open_composer_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('story_illustration_composer_sheet')),
        findsOneWidget,
      );

      // 填写角色固定外貌锚点并点击 AI 写词重新生成预览提示词
      await tester.enterText(
        find.byKey(const Key('composer_appearance_input')),
        '1girl, silver hair, white fox ears, red kimono',
      );
      await tester.tap(find.byKey(const Key('composer_redraft_prompt_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final promptField = tester.widget<TextField>(
        find.byKey(const Key('composer_prompt_input')),
      );
      expect(
        promptField.controller?.text ?? '',
        contains('white fox ears'),
      );
      expect(
        container
            .read(imageGenControllerProvider)
            .config
            .characterAppearances['char_fox'],
        '1girl, silver hair, white fox ears, red kimono',
      );
    });

    testWidgets('4. 消息内嵌剧情 CG 展廊、加载态卡片与全屏灯箱操作回调完整触发',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(420, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 合法 1×1 透明 PNG data URI，避免测试环境发起外部 HTTP 图片请求
      const tinyPngDataUri =
          'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

      const sampleItem = MessageIllustrationItem(
        id: 'ill_1',
        url: tinyPngDataUri,
        prompt: '1girl, moonlit tavern, glowing lanterns, anime visual novel CG',
        negativePrompt: 'lowres, blurry',
        model: 'gemini-2.5-flash-image',
        provider: 'chat_image',
        size: '832x1216',
        cost: 0.25,
        promptSource: 'writer_llm',
      );

      MessageIllustrationItem? redrawnItem;
      String? bgUrl;
      MessageIllustrationItem? deletedItem;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: MessageIllustrationsGallery(
                  illustrations: const [sampleItem],
                  accentColor: const Color(0xFF9C7CF8),
                  isGenerating: true,
                  onRegenerateWithPrompt: (it) => redrawnItem = it,
                  onUseAsBackground: (url) => bgUrl = url,
                  onDeleteIllustration: (it) => deletedItem = it,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('msg_illustration_card_ill_1')), findsOneWidget);
      expect(find.byKey(const Key('msg_illustration_loading_card')), findsOneWidget);

      // 点击 CG 卡片打开全屏高清灯箱 -> 点击「设为当前背景」
      await tester.tap(find.byKey(const Key('msg_illustration_card_ill_1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('gemini-2.5-flash-image'), findsOneWidget);
      expect(find.text('设为当前背景'), findsOneWidget);
      await tester.tap(find.text('设为当前背景'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(bgUrl, tinyPngDataUri);

      // 再次打开灯箱 -> 点击「改词重画」
      await tester.tap(find.byKey(const Key('msg_illustration_card_ill_1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('改词重画'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(redrawnItem?.id, 'ill_1');

      // 再次打开灯箱 -> 点击「删除」
      await tester.tap(find.byKey(const Key('msg_illustration_card_ill_1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(deletedItem?.id, 'ill_1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('5. 自带生图 API 与独立写词模型一键读取模型清单、自动匹配协议及 SD 步数边界零崩溃',
        (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(authControllerProvider.notifier).enterAsGuest();
      // 模拟后端合法最小步数 sdSteps=8，验证切到 SD WebUI 时 Slider 绝不触发断言异常
      await container.read(imageGenControllerProvider.notifier).saveConfig({
        'channelMode': 'custom',
        'customProvider': 'openai',
        'customBaseUrl': 'https://my-relay.example.com/v1',
        'sdSteps': 8,
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const ModelHubScreen(initialTab: 2),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 1) 点击「读取该 API 下的可用生图模型」并选中 Gemini 返图模型 -> 自动切换协议为 chat_image
      await tester.ensureVisible(
        find.byKey(const Key('img_query_custom_models_btn')),
      );
      await tester.tap(find.byKey(const Key('img_query_custom_models_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('gemini-2.5-flash-image-preview'),
        findsOneWidget,
      );
      await tester.tap(find.textContaining('gemini-2.5-flash-image-preview'));
      await tester.pumpAndSettle();

      // 2) 切换到 SD WebUI，验证 sdSteps=8 不触发 Slider 断言崩溃
      await tester.tap(find.text('本地 SD WebUI'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 3) 展开高级设置 -> 绑定独立便宜写词模型 -> 点击读取写词模型
      await tester.ensureVisible(
        find.text('高级：自定义写词系统提示词 & 独立写词小模型'),
      );
      await tester.tap(find.text('高级：自定义写词系统提示词 & 独立写词小模型'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('绑定独立便宜写词模型'));
      await tester.tap(find.text('绑定独立便宜写词模型'));
      await tester.pumpAndSettle();
      final writerUrlField = find.widgetWithText(TextField, '写词模型 Base URL');
      await tester.ensureVisible(writerUrlField);
      await tester.enterText(writerUrlField, 'https://api.deepseek.com/v1');
      await tester.ensureVisible(
        find.byKey(const Key('img_query_writer_models_btn')),
      );
      await tester.tap(find.byKey(const Key('img_query_writer_models_btn')));
      await tester.pumpAndSettle();
      expect(find.text('deepseek-chat'), findsOneWidget);
      await tester.tap(find.text('deepseek-chat'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    test('6. sanitizeSceneTextForImagePrompt 彻底剥离预设思维链、选项、状态栏与 OOC 并安全控长', () {
      final rawWithPresetCot = '''
<details><summary>◆ 小此思考中...</summary>
<tucao>这次通过思考了Master的指令，绝不踩ban词雷区！</tucao>
<konatan_planning~>
${'- 规则校验与剧情大纲：避免禁用词，输出 1500 字。\n' * 80}
</konatan_planning~>
</details>
<think>hidden chain of thought</think>
防弹玻璃单间内部弥漫着浓稠的淡粉色雾气，微弱的暖光落在银白色发丝与精致礼服肩带上。
<moyu_choices><option>选项一</option><option>选项二</option></moyu_choices>
<status>{"time":"23:40","location":"地下舞台"}</status>
((OOC: 下轮保持节奏))
''';
      expect(rawWithPresetCot.length, greaterThan(2400));

      final cleaned = sanitizeSceneTextForImagePrompt(rawWithPresetCot);
      expect(cleaned.length, lessThanOrEqualTo(2000));
      expect(cleaned, contains('防弹玻璃单间内部弥漫着浓稠的淡粉色雾气'));
      expect(cleaned, isNot(contains('小此思考中')));
      expect(cleaned, isNot(contains('Master的指令')));
      expect(cleaned, isNot(contains('konatan_planning')));
      expect(cleaned, isNot(contains('hidden chain of thought')));
      expect(cleaned, isNot(contains('选项一')));
      expect(cleaned, isNot(contains('地下舞台')));
      expect(cleaned, isNot(contains('OOC')));
    });
  });
}
