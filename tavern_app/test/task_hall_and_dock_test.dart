import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/presentation/widgets/right_dock_status_panel.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/task_hall_panel.dart';

TaskHallBundle _sampleRuleBundle() {
  return const TaskHallBundle(
    sourceUrl: 'https://renwu.momoaisite.com',
    ruleCount: 2,
    detailCount: 1,
    categories: <TaskHallCategory>[
      TaskHallCategory(name: '露出类任务', count: 1),
      TaskHallCategory(name: '侍奉类任务', count: 1),
    ],
    tasks: <TaskHallItem>[
      TaskHallItem(
        id: 'r1',
        title: '自带-基础露出类任务',
        category: '露出类任务',
        kind: 'rule',
        content: '<momo_rule>测试基础露出规则内容</momo_rule>',
        preview: '测试基础露出规则内容',
      ),
      TaskHallItem(
        id: 'r2',
        title: '管家礼仪侍奉规则',
        category: '侍奉类任务',
        kind: 'rule',
        content: '<momo_rule>侍奉类规则正文</momo_rule>',
        preview: '侍奉类规则正文',
      ),
    ],
  );
}

TaskHallBundle _sampleDetailBundle() {
  return const TaskHallBundle(
    sourceUrl: 'https://renwu.momoaisite.com',
    ruleCount: 2,
    detailCount: 1,
    categories: <TaskHallCategory>[
      TaskHallCategory(name: '陪玩类任务', count: 1),
    ],
    tasks: <TaskHallItem>[
      TaskHallItem(
        id: 'd1',
        title: '深夜派对共犯',
        category: '陪玩类任务',
        kind: 'detail',
        content: '[DETAIL_TASK_JSON]\n{"深夜派对共犯":{"任务地点":"步行街酒店"}}',
        preview: '完成派对指定互动目标',
        detailMeta: <String, dynamic>{
          'location': '步行街酒店',
          'goal': '完成派对指定互动目标',
        },
      ),
    ],
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('任务大厅与右侧停靠状态栏联动测试', () {
    testWidgets('任务大厅在 360px 窄栏下支持双榜切换、搜索过滤、一键填入状态栏与导入世界书且零溢出',
        (tester) async {
      TaskHallItem? appliedItem;
      String? importedTitle;

      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: TaskHallPanel(
              characterId: 'char_test',
              accentColor: const Color(0xFFFB7299),
              compact: true,
              hasTargetStatusSandbox: true,
              loaderOverride: ({required kind, required forceRefresh}) async {
                return kind == 'detail'
                    ? _sampleDetailBundle()
                    : _sampleRuleBundle();
              },
              importerOverride: (item, characterId) async {
                importedTitle = '${item.title}@$characterId';
                return <String, dynamic>{
                  'ok': true,
                  'worldbookTitle': '任务大厅规则库',
                  'boundToSession': true,
                };
              },
              onApplyToStatusSandbox: (item) => appliedItem = item,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 初始显示任务规则
      expect(find.text('自带-基础露出类任务'), findsOneWidget);
      expect(find.text('管家礼仪侍奉规则'), findsOneWidget);

      // 关键词搜索过滤
      await tester.enterText(
        find.byKey(const Key('task_hall_search_input')),
        '管家',
      );
      await tester.pumpAndSettle();
      expect(find.text('管家礼仪侍奉规则'), findsOneWidget);
      expect(find.text('自带-基础露出类任务'), findsNothing);

      // 清空搜索并测试「填入状态栏」与「导入世界书」
      await tester.enterText(find.byKey(const Key('task_hall_search_input')), '');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('task_hall_apply_r1')));
      await tester.pumpAndSettle();
      expect(appliedItem?.id, 'r1');

      await tester.tap(find.byKey(const Key('task_hall_import_r1')));
      await tester.pumpAndSettle();
      expect(importedTitle, '自带-基础露出类任务@char_test');

      // 切换到「详细任务」榜
      await tester.tap(find.byKey(const Key('task_hall_kind_detail')));
      await tester.pumpAndSettle();
      expect(find.text('深夜派对共犯'), findsOneWidget);
      expect(find.textContaining('步行街酒店'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('右侧停靠状态栏可点击任务大厅按钮原地切换进出而不销毁状态栏源', (tester) async {
      final plugin = TavernPluginModel.fromJson(const {
        'id': 'plg_aphrodite',
        'slug': 'aphrodite-hud',
        'name': 'Aphrodite',
        'version': '0.5.0',
        'author': 'Tester',
        'description': '状态栏',
        'runtimeType': 'sillytavern_js',
        'hasSandboxUi': true,
        'sandboxUrl': '/api/plugins/sandbox/plg_aphrodite/host.html?stoken=fake',
        'isEnabled': true,
        'loadOrder': 10,
      });

      final sources = collectRightDockStatusSources(
        <TavernPluginModel>[plugin],
        null,
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: SizedBox(
                width: 356,
                height: 700,
                child: RightDockStatusPanel(
                  characterId: 'char_luoling',
                  accentColor: const Color(0xFFFB7299),
                  sources: sources,
                  isPanelVisible: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 初始展示状态栏预览
      expect(find.byKey(const Key('right_dock_task_hall_btn')), findsOneWidget);
      expect(find.byKey(const Key('task_hall_panel')), findsNothing);

      // 点击「任务大厅」切入原生任务大厅
      await tester.tap(find.byKey(const Key('right_dock_task_hall_btn')));
      await tester.pump();
      expect(find.byKey(const Key('task_hall_panel')), findsOneWidget);

      // 再次点击切回状态栏
      await tester.tap(find.byKey(const Key('right_dock_task_hall_btn')));
      await tester.pump();
      expect(find.byKey(const Key('task_hall_panel')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
