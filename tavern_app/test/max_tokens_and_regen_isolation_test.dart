import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/presets/domain/prompt_preset.dart';
import 'package:tavern_app/features/presets/presentation/preset_controller.dart';
import 'package:tavern_app/features/presets/presentation/preset_manager_screen.dart';

class _TestPresetLibraryController extends PresetLibraryController {
  _TestPresetLibraryController(List<PromptPresetModel> initialPresets) {
    state = PresetLibraryState(
      presets: initialPresets,
      defaultPresetId: initialPresets.first.id,
      isLoading: false,
    );
  }

  @override
  Future<void> refresh({bool silent = false}) async {
    // 测试中保持预置数据，不发起远端拉取
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('Max Tokens 30000/65536 上限与精确输入回归测试', () {
    testWidgets(
      'PresetManagerScreen 展示 30000 不被 16384 截断，且支持 64K 快捷档与精确输入任意值',
      (tester) async {
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final izumiPreset = PromptPresetModel(
          id: 'preset_izumi_test',
          name: 'Izumi_0923',
          description: '由外部预设 JSON 导入',
          isOfficial: false,
          sampling: const PresetSampling(
            temperature: 1.0,
            topP: 1.0,
            maxTokens: 30000,
          ),
          prompts: PromptPresetModel.fallbackBuiltins().first.prompts,
        );

        final container = ProviderContainer(
          overrides: [
            presetLibraryProvider.overrideWith(
              (_) => _TestPresetLibraryController([izumiPreset]),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: const PresetManagerScreen(
                initialPresetId: 'preset_izumi_test',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 切到「采样参数与正则」Tab
        await tester.tap(find.text('采样参数与正则'));
        await tester.pumpAndSettle();

        final maxCard = find.byKey(const Key('preset_max_tokens_card'));
        await tester.scrollUntilVisible(
          maxCard,
          240,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();

        // 1. 原值 30000 完整展示且滑块上限已放宽到 65536
        expect(
          tester
              .widget<Text>(
                find.byKey(const Key('preset_max_tokens_value_text')),
              )
              .data,
          '30000',
        );
        final slider = tester.widget<Slider>(
          find.byKey(const Key('preset_max_tokens_slider')),
        );
        expect(slider.max, 65536.0);
        expect(slider.value, 30000.0);

        // 2. 点击 64K 快捷档位立即切换到 65536
        final chip64k = find.byKey(const Key('preset_max_tokens_chip_65536'));
        await tester.ensureVisible(chip64k);
        await tester.tap(chip64k);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(const Key('preset_max_tokens_value_text')),
              )
              .data,
          '65536',
        );

        // 3. 点击右上角精确编辑按钮，输入非 256 倍数 30000 完整保留不被截断
        final editBtn = find.byKey(const Key('preset_max_tokens_edit_btn'));
        await tester.drag(find.byType(Scrollable).last, const Offset(0, 180));
        await tester.pumpAndSettle();
        await tester.ensureVisible(editBtn);
        await tester.pumpAndSettle();
        await tester.tap(editBtn);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('preset_max_tokens_dialog_input')),
          '30000',
        );
        await tester.tap(
          find.byKey(const Key('preset_max_tokens_dialog_confirm')),
        );
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<Text>(
                find.byKey(const Key('preset_max_tokens_value_text')),
              )
              .data,
          '30000',
        );
      },
    );
  });

  group('连续重生成/切换分支思考块 UI 状态完全隔离测试', () {
    testWidgets(
      '展开分支 0 思考块后切换到分支 1，分支 1 折叠块独立重置且不残留旧分支思考内容',
      (tester) async {
        final msgB0 = ChatMessage(
          id: 'msg_regen_ui_1',
          role: MessageRole.assistant,
          branches: const [
            '<thinking>分支零专属旧思考：去密室</thinking>\n\n分支零正式正文。',
            '<thinking>分支一专属新思考：去屋顶</thinking>\n\n分支一正式正文。',
          ],
          activeBranchIndex: 0,
          createdAt: DateTime(2026, 12, 29, 10, 0),
        );

        final branchNotifier = ValueNotifier<int>(0);
        addTearDown(branchNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: Scaffold(
                body: ValueListenableBuilder<int>(
                  valueListenable: branchNotifier,
                  builder: (_, activeIdx, __) {
                    return SingleChildScrollView(
                      child: ChatMessageItem(
                        message: msgB0.copyWith(activeBranchIndex: activeIdx),
                        characterName: '泉此方',
                        accentColor: const Color(0xFFFB7299),
                        isLatestAssistant: true,
                        prefs: const UiPreferences(),
                        onSwipeBranch: (_) {},
                        onRegenerate: () {},
                        onEdit: (_) {},
                        onDelete: () {},
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 默认折叠，不显示思考内容
        expect(find.text('分支零正式正文。'), findsOneWidget);
        expect(find.textContaining('分支零专属旧思考'), findsNothing);

        // 点击展开分支 0 的思考块
        await tester.tap(find.text('思维链 · 推理过程'));
        await tester.pumpAndSettle();
        expect(find.textContaining('分支零专属旧思考'), findsOneWidget);

        // 切换到分支 1（模拟重生成完成 / 切换分支）：新分支思考块必须重置为独立折叠态，不显示任何旧分支思考
        branchNotifier.value = 1;
        await tester.pumpAndSettle();
        expect(find.text('分支一正式正文。'), findsOneWidget);
        expect(find.textContaining('分支零专属旧思考'), findsNothing);
        expect(find.textContaining('分支一专属新思考'), findsNothing);

        // 再手动展开分支 1 的思考块，应展示分支 1 新思考
        await tester.tap(find.text('思维链 · 推理过程'));
        await tester.pumpAndSettle();
        expect(find.textContaining('分支一专属新思考'), findsOneWidget);
        expect(find.textContaining('分支零专属旧思考'), findsNothing);
      },
    );
  });
}
