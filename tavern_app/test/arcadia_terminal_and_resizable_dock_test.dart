import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/platform/local_subscription_types.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/arcadia/presentation/arcadia_terminal_view.dart';
import 'package:tavern_app/features/chat/presentation/widgets/right_dock_status_panel.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view.dart';
import 'package:tavern_app/shared/widgets/desktop_cinema_fx.dart';

Map<String, dynamic> _mockArcadiaBootstrap() {
  return <String, dynamic>{
    'ok': true,
    'upstream': <String, dynamic>{
      'repo': 'QingyuanSTUDIO/ArcadiaItemWorkshop-v2',
      'version': '2.24.0',
      'source': 'github_raw',
      'vocabulary': <String, dynamic>{
        'types': <String, dynamic>{
          '道具': <String>['工具', '凭证'],
          '装备': <String>['外套'],
        },
        'tagGroups': <String, dynamic>{
          '特性': <String>['魔法', '科技'],
        },
      },
      'announcement': <String, dynamic>{
        'version': '2.24.0',
        'title': '版本更新',
        'body': '实时追踪上游仓库',
      },
    },
    'profile': <String, dynamic>{
      'nickname': '艾琳娜',
      'shortCode': '#805887',
      'points': 4500,
      'activeTitleId': 'traveler',
      'activeTitleName': '万界旅者',
      'titles': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'traveler',
          'name': '万界旅者',
          'desc': '基础称号',
          'unlocked': true,
        },
      ],
      'questStats': <String, dynamic>{
        'total': 2,
        'byRank': <String, int>{'S': 1, 'E': 1},
      },
    },
    'state': <String, dynamic>{
      'enabled': true,
      'injectToPrompt': true,
      'currencyUnit': '加隆',
      'selectedCharacterId': 'c_main',
      'world': <String, dynamic>{
        'dayLabel': '第1日 10:40',
        'region': '下城区 - 南门内关卡',
        'visibility': '公开',
        'weather': '晴，早春微风穿城门',
        'presentCount': 2,
      },
      'characters': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'c_main',
          'name': '艾琳娜',
          'role': 'protagonist',
          'title': '主角',
          'currency': 300,
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'itm_ring',
              'name': '分离环',
              'category': '道具',
              'itemType': '工具',
              'quality': '传说',
              'quantity': 6,
              'unit': '件',
              'value': 5000,
              'state': '完美',
              'durability': 100,
              'maxDurability': 100,
              'description': '成对共鸣的幽蓝空间折跃环。',
              'effects': <String>['空间无损截断', '感官全域回传'],
              'origin': '阿卡狄亚秘库',
              'locked': false,
              'equipped': false,
            },
          ],
        },
        <String, dynamic>{
          'id': 'c_hans',
          'name': '汉斯',
          'role': 'favorite',
          'title': '忠实下属',
          'relation': '忠实下属',
          'affinity': 35,
          'currency': 80,
          'items': const <Map<String, dynamic>>[],
        },
      ],
      'quests': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'q_1',
          'title': '查明南门走私线索',
          'rank': 'A',
          'status': 'active',
          'rewardDilong': 150,
          'description': '潜入下城商业区搜集证据',
        },
      ],
    },
  };
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('阿卡狄亚原生终端与可拉伸右侧工具栏测试', () {
    testWidgets('阿卡狄亚终端在 1100px 宽屏呈现三栏大师视图，在 320px 窄栏切换 7 大模块零溢出',
        (tester) async {
      // 1. 1100px 宽屏三栏视图
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              bootstrapLoaderOverride: (_, __) async => _mockArcadiaBootstrap(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('阿卡狄亚终端'), findsOneWidget);
      expect(find.text('2.24.0'), findsOneWidget);
      expect(find.text('人物列表'), findsOneWidget);
      expect(find.text('分离环'), findsWidgets);
      expect(find.textContaining('空间无损截断'), findsWidgets);
      expect(tester.takeException(), isNull);

      // 2. 切换为 320px 极窄侧栏并逐一遍历全部 7 大标签页
      tester.view.physicalSize = const Size(320, 720);
      await tester.pumpAndSettle();

      for (final tabId in const [
        'characters',
        'items',
        'network',
        'quests',
        'world',
        'archive',
        'tools',
      ]) {
        final tabFinder = find.byKey(Key('arcadia_tab_$tabId'));
        await tester.ensureVisible(tabFinder);
        await tester.tap(tabFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      expect(find.textContaining('QingyuanSTUDIO/ArcadiaItemWorkshop-v2'),
          findsOneWidget);
    });

    testWidgets('右侧停靠状态栏在 280px 极窄与 780px 宽屏均零溢出，且支持阿卡狄亚切换与宽屏速切',
        (tester) async {
      var widthCycled = 0;
      final plugin = TavernPluginModel.fromJson(const {
        'id': 'plg_nde',
        'slug': 'nde-story',
        'name': 'NDE 故事生态',
        'version': '5.4.0',
        'author': 'Tester',
        'description': '状态栏',
        'runtimeType': 'sillytavern_js',
        'hasSandboxUi': true,
        'sandboxUrl': '/api/plugins/sandbox/plg_nde/host.html?stoken=fake',
        'isEnabled': true,
        'loadOrder': 10,
      });
      final sources = collectRightDockStatusSources(
        <TavernPluginModel>[plugin],
        null,
      );

      for (final w in const [280.0, 780.0]) {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: Scaffold(
                body: SizedBox(
                  width: w,
                  height: 700,
                  child: RightDockStatusPanel(
                    characterId: 'char_luoling',
                    accentColor: const Color(0xFFFB7299),
                    sources: sources,
                    isPanelVisible: true,
                    onCycleWidthPreset: () => widthCycled += 1,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('right_dock_arcadia_btn')), findsOneWidget);
        expect(find.byKey(const Key('right_dock_width_preset_btn')),
            findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.tap(find.byKey(const Key('right_dock_width_preset_btn')));
      await tester.pump();
      expect(widthCycled, 1);

      await tester.tap(find.byKey(const Key('right_dock_arcadia_btn')));
      await tester.pump();
      expect(find.byKey(const Key('arcadia_terminal_root')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('右侧拉伸分屏手柄正确响应拖拽开始、水平位移、结束与双击重置', (tester) async {
      var started = false;
      var ended = false;
      var reset = false;
      double totalDx = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                height: 400,
                child: DesktopResizableSplitHandle(
                  key: const Key('test_inspector_handle'),
                  accentColor: Colors.pinkAccent,
                  secondaryColor: Colors.amber,
                  onDragStart: () => started = true,
                  onDragDelta: (dx) => totalDx += dx,
                  onDragEnd: () => ended = true,
                  onDoubleTapReset: () => reset = true,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.drag(
        find.byKey(const Key('test_inspector_handle')),
        const Offset(-120, 0),
      );
      await tester.pumpAndSettle();
      expect(started, isTrue);
      expect(ended, isTrue);
      expect(totalDx, lessThan(-40));

      final center = tester.getCenter(find.byKey(const Key('test_inspector_handle')));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(reset, isTrue);
    });

    testWidgets('阿卡狄亚独立生命周期弹窗（AI 编辑 / 新增物品 / 调金额 / 新增人物 / 新建委托）开关退出动画期零崩溃',
        (tester) async {
      tester.view.physicalSize = const Size(900, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              bootstrapLoaderOverride: (_, __) async => _mockArcadiaBootstrap(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 打开并取消 AI 编辑弹窗
      await tester.tap(find.byKey(const Key('arcadia_ai_edit_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('AI 编辑 · 直连酒馆当前模型'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 2. 打开并取消新增物品弹窗
      await tester.tap(find.byKey(const Key('arcadia_add_item_btn')));
      await tester.pumpAndSettle();
      expect(find.text('新增随身物品'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 3. 打开并取消调整货币弹窗
      await tester.tap(find.text('调金额'));
      await tester.pumpAndSettle();
      expect(find.text('调整货币与单位'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 4. 切人物页打开并取消登记新人物弹窗
      await tester.tap(find.byKey(const Key('arcadia_tab_characters')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新增人物'));
      await tester.pumpAndSettle();
      expect(find.text('登记新人物'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 5. 切任务页打开并取消新建委托弹窗
      await tester.tap(find.byKey(const Key('arcadia_tab_quests')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建委托'));
      await tester.pumpAndSettle();
      expect(find.text('新建委托任务'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    test('流式预览清洗不误伤合法字面量换行表情标签与 HTML5 progress，且沙盒控制器队列不丢消息', () {
      expect(
        stripPartialLocalStatusForDisplay(r'\n<微笑>她轻轻抬起眼眸看着你。'),
        '<微笑>她轻轻抬起眼眸看着你。',
      );
      expect(
        stripPartialLocalStatusForDisplay(r'\n\n\n\n<current_event>\n任务进行中'),
        '',
      );
      expect(
        stripPartialLocalStatusForDisplay(
          '进度条：<progress value="60" max="100">60%</progress>正常文本',
        ),
        contains('<progress value="60" max="100">'),
      );

      final ctrl = PluginSandboxController();
      ctrl.postMessage(const {'type': 'task_hall_apply', 'title': '测试任务'});
      final pending = ctrl.takePending();
      expect(pending.length, 1);
      expect(pending.first['title'], '测试任务');
      expect(ctrl.takePending(), isEmpty);
      ctrl.dispose();
    });
  });
}
