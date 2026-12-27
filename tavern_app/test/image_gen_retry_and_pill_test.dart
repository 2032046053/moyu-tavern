import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/galgame_theater_stage.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/image_gen/domain/image_gen_models.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_controller.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_studio_widgets.dart';

const _tinyPngDataUri =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

CharacterCardModel _sampleCharacter() {
  return const CharacterCardModel(
    id: 'char_retry_test',
    name: '星野 奏',
    title: '草莓汽水主唱',
    tagline: '回声地下室',
    tags: ['日常', '治愈'],
    themeColors: [Color(0xFF1F163D), Color(0xFF12182D)],
    accentColor: Color(0xFFFB7299),
    systemPersona: '温柔且爱笑的地下室主唱。',
    openingMessage: '今晚的风很舒服呢。',
    lastActiveLabel: '刚刚',
    lastMessagePreview: '今晚的风很舒服呢。',
    lorebookCount: 1,
    initialLocation: 'Livehouse 后台休息室',
    initialAffinity: 92,
  );
}

ChatMessage _sampleAssistantMessage({
  String id = 'msg_ai_1',
  List<MessageIllustrationItem> illustrations = const [],
}) {
  return ChatMessage(
    id: id,
    role: MessageRole.assistant,
    branches: const ['她靠在窗边轻轻晃着玻璃杯，回过头冲你笑了一下：「今晚的演出还没结束呢。」'],
    activeBranchIndex: 0,
    createdAt: DateTime(2026, 12, 26, 20, 30),
    illustrations: illustrations,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('剧情生图失败重试卡片与消息底部一键配图胶囊回归测试', () {
    test('1. ImageGenController 记录、读取与清除按消息隔离的失败信息与保留提示词', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(imageGenControllerProvider.notifier);
      ctrl.recordFailureForMessage(
        'msg_a',
        message: 'HTTP 520: 上游生图网关连接异常',
        prompt: '1girl, warm indoor stage lights, anime CG',
        negativePrompt: 'lowres, blurry',
      );

      final st = container.read(imageGenControllerProvider);
      expect(st.errorForMessage('msg_a'), 'HTTP 520: 上游生图网关连接异常');
      expect(
        st.failureForMessage('msg_a')?.prompt,
        '1girl, warm indoor stage lights, anime CG',
      );
      expect(st.failureForMessage('msg_a')?.negativePrompt, 'lowres, blurry');
      expect(st.errorForMessage('msg_other'), isNull);

      ctrl.clearFailureForMessage('msg_a');
      expect(
        container.read(imageGenControllerProvider).errorForMessage('msg_a'),
        isNull,
      );
    });

    testWidgets(
      '2. MessageIllustrationsGallery 展示实时阶段文案与常驻失败重试卡片，360px 与 1440px 零溢出',
      (WidgetTester tester) async {
        var retryTapped = 0;
        var editRetryTapped = 0;
        var dismissTapped = 0;

        for (final size in [const Size(360, 780), const Size(1440, 900)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          // A) 生成中阶段实时文案
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(16),
                    child: MessageIllustrationsGallery(
                      illustrations: [],
                      accentColor: Color(0xFFFB7299),
                      isGenerating: true,
                      stageText: '正在调用 gpt-image-2.6 绘制剧情插画...',
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('msg_illustration_loading_card')),
            findsOneWidget,
          );
          expect(
            find.textContaining('正在调用 gpt-image-2.6 绘制剧情插画'),
            findsOneWidget,
          );

          // B) 生图失败后常驻失败重试卡片（一键重试 / 改词换模型 / 关闭）
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: Scaffold(
                  body: Padding(
                    padding: const EdgeInsets.all(16),
                    child: MessageIllustrationsGallery(
                      illustrations: const [],
                      accentColor: const Color(0xFFFB7299),
                      isGenerating: false,
                      failedError:
                          '生图接口调用失败 (HTTP 520: 上游生图网关连接异常或响应不完整)',
                      onRetryDirect: () => retryTapped++,
                      onEditPromptRetry: () => editRetryTapped++,
                      onDismissError: () => dismissTapped++,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('msg_illustration_failed_card')),
            findsOneWidget,
          );
          expect(find.text('剧情插画未能生成'), findsOneWidget);
          expect(find.text('一键重试'), findsOneWidget);
          expect(find.text('改词 / 换模型'), findsOneWidget);

          await tester.tap(find.byKey(const Key('msg_illustration_retry_btn')));
          await tester.tap(
            find.byKey(const Key('msg_illustration_edit_retry_btn')),
          );
          await tester.tap(
            find.byKey(const Key('msg_illustration_dismiss_error_btn')),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        expect(retryTapped, 2);
        expect(editRetryTapped, 2);
        expect(dismissTapped, 2);

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );

    testWidgets(
      '3. ChatMessageItem 在沉浸与气泡模式下均展示一键「配图 / 重试配图 / 再画一张」胶囊与失败卡片且零溢出',
      (WidgetTester tester) async {
        final configs = <(ReadingMode, Size)>[
          (ReadingMode.immersive, const Size(360, 780)),
          (ReadingMode.immersive, const Size(1440, 900)),
          (ReadingMode.bubble, const Size(360, 780)),
          (ReadingMode.bubble, const Size(1440, 900)),
        ];

        for (final (mode, size) in configs) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          var drawCalls = 0;
          var directRetryCalls = 0;
          var editRetryCalls = 0;
          var dismissCalls = 0;

          final prefs = UiPreferences(readingMode: mode);

          Widget buildItem({
            List<MessageIllustrationItem> illustrations = const [],
            bool isGeneratingIllustration = false,
            String? illustrationError,
          }) {
            return ProviderScope(
              child: MaterialApp(
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: ChatMessageItem(
                      message: _sampleAssistantMessage(
                        id: 'msg_${mode.name}',
                        illustrations: illustrations,
                      ),
                      characterName: '星野 奏',
                      accentColor: const Color(0xFFFB7299),
                      isLatestAssistant: true,
                      prefs: prefs,
                      onSwipeBranch: (_) {},
                      onRegenerate: () {},
                      onEdit: (_) {},
                      onDelete: () {},
                      onPeekInnerThought: () {},
                      onGenerateIllustration: () => drawCalls++,
                      isGeneratingIllustration: isGeneratingIllustration,
                      illustrationStageText: '正在构思画面提示词...',
                      illustrationError: illustrationError,
                      onRetryIllustrationDirect: () => directRetryCalls++,
                      onEditPromptRetryIllustration: () => editRetryCalls++,
                      onDismissIllustrationError: () => dismissCalls++,
                    ),
                  ),
                ),
              ),
            );
          }

          // 状态 1：未生图 -> 显示「配图」胶囊，点击触发 onGenerateIllustration
          await tester.pumpWidget(buildItem());
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final pillFinder = find.byKey(
            Key('message_illustration_pill_msg_${mode.name}'),
          );
          expect(pillFinder, findsOneWidget);
          expect(find.text('配图'), findsOneWidget);
          await tester.tap(pillFinder);
          await tester.pump();
          expect(drawCalls, 1);

          // 状态 2：生图失败 -> 胶囊切换为「重试配图」并展示常驻失败重试卡片
          await tester.pumpWidget(
            buildItem(illustrationError: '上游返回 400 内容策略限制'),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('重试配图'), findsOneWidget);
          expect(
            find.byKey(const Key('msg_illustration_failed_card')),
            findsOneWidget,
          );
          await tester.tap(pillFinder);
          await tester.pump();
          expect(directRetryCalls, 1);

          await tester.tap(
            find.byKey(const Key('msg_illustration_edit_retry_btn')),
          );
          await tester.tap(
            find.byKey(const Key('msg_illustration_dismiss_error_btn')),
          );
          await tester.pump();
          expect(editRetryCalls, 1);
          expect(dismissCalls, 1);

          // 状态 3：已有插画 -> 胶囊切换为「再画一张」
          await tester.pumpWidget(
            buildItem(
              illustrations: const [
                MessageIllustrationItem(
                  id: 'cg_ok_1',
                  url: _tinyPngDataUri,
                  prompt: '1girl, stage lights',
                  model: 'gpt-image-2.6',
                  provider: 'openai',
                  size: '832x1216',
                ),
              ],
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('再画一张'), findsOneWidget);
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );

    testWidgets(
      '4. GalgameTheaterStage 生图失败时展示紧凑重试条与「重试配图」按钮且 360px/1280px 零溢出',
      (WidgetTester tester) async {
        var retryTapped = 0;
        var editTapped = 0;
        var dismissTapped = 0;

        for (final size in [const Size(360, 780), const Size(1280, 860)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: Scaffold(
                  body: GalgameTheaterStage(
                    character: _sampleCharacter(),
                    messages: [_sampleAssistantMessage(id: 'msg_gal_1')],
                    isGenerating: false,
                    onSelectChoice: (_) {},
                    onGenerateIllustration: (_) {},
                    illustrationError: '上游生图网关连接超时 (HTTP 524)',
                    onRetryIllustrationDirect: (_) => retryTapped++,
                    onEditPromptRetryIllustration: (_) => editTapped++,
                    onDismissIllustrationError: (_) => dismissTapped++,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('galgame_illustration_status_strip')),
            findsOneWidget,
          );
          expect(find.text('重试配图'), findsOneWidget);

          await tester.tap(
            find.byKey(const Key('galgame_illustration_retry_btn')),
          );
          await tester.tap(
            find.byKey(const Key('galgame_illustration_edit_retry_btn')),
          );
          await tester.tap(
            find.byKey(const Key('galgame_illustration_dismiss_btn')),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }

        expect(retryTapped, 2);
        expect(editTapped, 2);
        expect(dismissTapped, 2);

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );

    testWidgets(
      '5. 带操作按钮的生图失败 SnackBar 显式设置 persist=false 后到时自动消失，不再常驻屏幕',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      ScaffoldMessenger.of(ctx)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          SnackBar(
                            duration: const Duration(seconds: 5),
                            persist: false,
                            showCloseIcon: true,
                            content: const Text(
                              "生图失败：生图接口调用失败 (HTTP 403: Model '[即梦]seedream-5.5-nsfw' is not allowed)",
                            ),
                            action: SnackBarAction(
                              label: '立即重试',
                              onPressed: () {},
                            ),
                          ),
                        );
                    },
                    child: const Text('触发失败提示'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('触发失败提示'));
        await tester.pumpAndSettle();
        expect(find.textContaining('生图失败：'), findsOneWidget);
        expect(find.text('立即重试'), findsOneWidget);

        // 等待 5 秒 + 退出动画后，失败提示必须自动消失
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.textContaining('生图失败：'), findsNothing);
      },
    );

    testWidgets(
      '6. 生图工坊配置面板默认开启「按剧情上下文自动写入 NSFW 画面元素」并可自由切换保存',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(640, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const Scaffold(
                body: SingleChildScrollView(
                  child: ImageGenSettingsPanel(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final nsfwSwitch = find.byKey(const Key('img_allow_nsfw_prompt_switch'));
        await tester.ensureVisible(nsfwSwitch);
        await tester.pumpAndSettle();
        expect(nsfwSwitch, findsOneWidget);
        expect(container.read(imageGenControllerProvider).config.allowNsfwPrompt, isTrue);

        await tester.tap(nsfwSwitch);
        await tester.pumpAndSettle();
        final saveBtn = find.byKey(const Key('img_save_config_btn'));
        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(container.read(imageGenControllerProvider).config.allowNsfwPrompt, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
