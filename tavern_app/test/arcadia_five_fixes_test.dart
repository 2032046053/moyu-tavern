import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/arcadia/domain/arcadia_models.dart';
import 'package:tavern_app/features/arcadia/presentation/arcadia_terminal_view.dart';
import 'package:tavern_app/features/arcadia/presentation/widgets/arcadia_character_detail_panel.dart';
import 'package:tavern_app/features/arcadia/presentation/widgets/arcadia_task_hall_bridge_dialog.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/task_hall_panel.dart';

Map<String, dynamic> _mockFullArcadiaBootstrap({bool extConnected = false}) {
  return <String, dynamic>{
    'ok': true,
    'upstream': <String, dynamic>{
      'repo': 'QingyuanSTUDIO/ArcadiaItemWorkshop-v2',
      'version': '2.24.0',
      'source': 'github_raw',
      'vocabulary': <String, dynamic>{
        'types': <String, dynamic>{
          '道具': <String>['工具'],
        },
        'tagGroups': <String, dynamic>{},
      },
      'announcement': <String, dynamic>{
        'version': '2.24.0',
        'title': '原插件同步正常',
        'body': '支持原服账号密码直连',
      },
    },
    'profile': <String, dynamic>{
      'nickname': '林川',
      'shortCode': '#805887',
      'points': 1200,
      'activeTitleId': 'traveler',
      'activeTitleName': '万界旅者',
      'titles': const <Map<String, dynamic>>[],
      'questStats': const <String, dynamic>{'total': 1, 'byRank': <String, int>{'B': 1}},
      'externalServerUrl': extConnected ? 'https://arcadia.example.com' : '',
      'hasExternalToken': extConnected,
      'externalUsername': extConnected ? 'linchuan_v2' : '',
      'externalConnected': extConnected,
      'externalPoints': extConnected ? 2880 : 0,
    },
    'state': <String, dynamic>{
      'enabled': true,
      'injectToPrompt': true,
      'currencyUnit': '加隆',
      'selectedCharacterId': 'c_main',
      'world': <String, dynamic>{
        'dayLabel': '第1日 傍晚',
        'region': '永安路花店',
        'visibility': '公开',
        'weather': '微风晴朗',
        'sceneDesc': '花店白天营业已近尾声。',
        'presentCount': 2,
        'worldName': '滨海现代都市',
        'era': '现代近未来',
        'overview': '线下商圈与地下直播拍卖交织的现代滨海都市。',
        'coreRules': <String>['匿名面具规则：参拍主播需佩戴面具'],
        'locations': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'loc_1',
            'name': '永安路花店',
            'kind': '当前地点',
            'description': '主角经营的旧城区花店',
            'isCurrent': true,
          },
          <String, dynamic>{
            'id': 'loc_2',
            'name': '滨海港地下拍卖会场',
            'kind': '世界地点',
            'description': '藏匿在码头地下的奢华竞拍厅',
            'isCurrent': false,
          },
        ],
        'factions': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'fac_1',
            'name': '星穹直播公会',
            'stance': '敌对',
            'territory': '市中心商业塔',
            'desc': '掌控半数虚拟主播合约的大型资本势力',
          },
        ],
        'loreEntries': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'lore_1',
            'title': '地下拍卖会核心规则',
            'category': '世界规则',
            'summary': '采用加隆与信用点实时结算。',
            'source': '角色卡内置世界书',
          },
        ],
        'worldEvents': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'evt_1',
            'timeLabel': '第1~4楼',
            'title': '花店雨夜初遇',
            'summary': '明前奶绿躲进永安路花店求助。',
          },
        ],
        'coverage': <String, dynamic>{
          'worldbookCount': 2,
          'worldbookEntriesTotal': 12,
          'recognizedWorldEntries': 6,
          'memoryEntriesTotal': 3,
          'acuTablesCount': 1,
        },
      },
      'characters': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'c_main',
          'name': '艾琳娜',
          'role': 'protagonist',
          'title': '主角',
          'currency': 300,
          'overview': <String, dynamic>{
            'age': '21岁',
            'gender': '女',
            'race': '人类',
            'occupation': '商队领主',
            'attributes': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'a1', 'name': '魅力', 'value': 75, 'maxValue': 100},
            ],
          },
          'skills': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'sk_1',
              'name': '剑术',
              'category': '体术',
              'level': '熟练',
              'progress': 65,
              'description': '自幼在沃顿领习练的实用剑术。',
            },
          ],
          'effects': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'ef_1',
              'name': '星辉庇护',
              'kind': '增益',
              'duration': '持续',
              'description': '轻微提升精力恢复。',
            },
          ],
          'body': <String, dynamic>{
            'height': '166cm',
            'clothing': '深蓝长风衣与银扣皮靴',
            'condition': '精力充沛',
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'bp_1', 'part': '右手', 'state': '微茧', 'description': '常年握剑留下'},
            ],
          },
          'relations': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'rel_1',
              'targetName': '汉斯',
              'relationType': '忠实下属',
              'affinity': 35,
              'summary': '最信赖的商队护卫队长',
            },
          ],
          'tattoos': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'tat_1',
              'name': '星环印记',
              'part': '锁骨',
              'kind': '契约印记',
              'effect': '共鸣终端',
              'description': '淡粉色微光星环纹路',
            },
          ],
          'modifications': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'mod_1',
              'name': '神经链接界面',
              'part': '后颈',
              'kind': '魔法改造',
              'state': '运行正常',
              'effect': '静默唤醒阿卡狄亚资料库',
            },
          ],
          'items': const <Map<String, dynamic>>[],
        },
        <String, dynamic>{
          'id': 'c_hans',
          'name': '汉斯',
          'role': 'favorite',
          'title': '护卫队长',
          'relation': '忠实下属',
          'affinity': 35,
          'currency': 80,
          'items': const <Map<String, dynamic>>[],
        },
      ],
      'quests': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'q_th_1',
          'title': '自带-基础露出类任务',
          'rank': 'B',
          'status': 'active',
          'rewardDilong': 120,
          'source': 'task_hall',
          'category': '露出类任务',
          'targetCharacterId': 'c_hans',
          'targetCharacterName': '汉斯',
          'description': '完成指定街头展示任务',
          'ruleContent': '# 规则细则\n按阶段完成展示',
          'rewardEffects': <Map<String, dynamic>>[
            <String, dynamic>{'id': 're1', 'type': 'affinity', 'delta': 10, 'label': '好感度 +10'},
            <String, dynamic>{'id': 're2', 'type': 'attribute', 'name': '胆量', 'delta': 8, 'label': '胆量 +8'},
          ],
        },
      ],
    },
  };
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('阿卡狄亚终端 5 项整改前端 UI 与零溢出回归测试', () {
    testWidgets('人物界面完整展示 7 大子页签（概览/技能/效果/身体/关系/纹身/改造）且宽窄屏零溢出',
        (tester) async {
      for (final size in const [Size(1100, 760), Size(320, 700)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: ArcadiaTerminalView(
                characterId: 'char_elena',
                accentColor: const Color(0xFFF472B6),
                initialTab: 'characters',
                bootstrapLoaderOverride: (_, __) async =>
                    _mockFullArcadiaBootstrap(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('艾琳娜'), findsWidgets);
        expect(find.byKey(const Key('arcadia_char_sync_db_btn')), findsOneWidget);

        // 逐一切换全部 7 大人物子页签并校验内容与零溢出
        final subExpectations = <(String, String)>[
          ('overview', '基础概览'),
          ('skills', '剑术'),
          ('effects', '星辉庇护'),
          ('body', '深蓝长风衣与银扣皮靴'),
          ('relations', '忠实下属'),
          ('tattoos', '星环印记'),
          ('modifications', '神经链接界面'),
        ];
        for (final entry in subExpectations) {
          final tab = find.byKey(Key('arcadia_char_subtab_${entry.$1}'));
          await tester.ensureVisible(tab);
          await tester.tap(tab);
          await tester.pumpAndSettle();
          expect(find.textContaining(entry.$2), findsWidgets);
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('阿卡狄亚网络显示原插件服务器账号密码登录入口与已连接服切换器',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1. 未连接态：可见「连接原插件服 / 账号密码登录」并能弹出登录窗
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              initialTab: 'network',
              bootstrapLoaderOverride: (_, __) async =>
                  _mockFullArcadiaBootstrap(extConnected: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('arcadia_external_login_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('arcadia_external_login_btn')));
      await tester.pumpAndSettle();
      expect(find.text('连接原阿卡狄亚插件服务器'), findsOneWidget);
      expect(find.byKey(const Key('arcadia_ext_url_input')), findsOneWidget);
      expect(find.byKey(const Key('arcadia_ext_user_input')), findsOneWidget);
      expect(find.byKey(const Key('arcadia_ext_pass_input')), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 2. 已连接态：展示原服账号、原服余额与双服切换按钮
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              key: const Key('arcadia_connected_ext_view'),
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              initialTab: 'network',
              bootstrapLoaderOverride: (_, __) async =>
                  _mockFullArcadiaBootstrap(extConnected: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('linchuan_v2'), findsOneWidget);
      expect(find.text('2880 狄隆'), findsOneWidget);
      expect(find.byKey(const Key('arcadia_src_external_btn')), findsOneWidget);
      expect(find.byKey(const Key('arcadia_src_local_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('全量世界观页展示世界书覆盖率、多地点全图、势力、世界词条与当前场景切片',
        (tester) async {
      tester.view.physicalSize = const Size(340, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              initialTab: 'world',
              bootstrapLoaderOverride: (_, __) async =>
                  _mockFullArcadiaBootstrap(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('世界书 2 本 / 12 词条'), findsOneWidget);
      expect(find.textContaining('已知地点 2 处'), findsOneWidget);
      expect(find.textContaining('势力组织 1 个'), findsOneWidget);

      for (final pair in const <(String, String)>[
        ('locations', '滨海港地下拍卖会场'),
        ('factions', '星穹直播公会'),
        ('lore', '地下拍卖会核心规则'),
        ('scene', '保存世界实况'),
      ]) {
        final tab = find.byKey(Key('arcadia_world_subtab_${pair.$1}'));
        await tester.ensureVisible(tab);
        await tester.tap(tab);
        await tester.pumpAndSettle();
        expect(find.textContaining(pair.$2), findsWidgets);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('任务大厅与阿卡狄亚任务页双向联动：展示接取按钮、目标人物与属性奖励结算项',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1. 阿卡狄亚任务页展示来自任务大厅的任务、目标人物及属性奖励胶囊
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              initialTab: 'quests',
              bootstrapLoaderOverride: (_, __) async =>
                  _mockFullArcadiaBootstrap(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('目标人物：汉斯'), findsOneWidget);
      expect(find.text('好感度 +10'), findsOneWidget);
      expect(find.text('胆量 +8'), findsOneWidget);
      expect(find.text('完成并修改属性'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. 任务大厅卡片展示「接取到阿卡狄亚」主操作按钮
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: TaskHallPanel(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              loaderOverride: ({required kind, required forceRefresh}) async =>
                  const TaskHallBundle(
                sourceUrl: 'https://renwu.momoaisite.com',
                ruleCount: 1,
                detailCount: 0,
                categories: <TaskHallCategory>[
                  TaskHallCategory(name: '露出类任务', count: 1),
                ],
                tasks: <TaskHallItem>[
                  TaskHallItem(
                    id: 'th_1',
                    title: '自带-基础露出类任务',
                    category: '露出类任务',
                    kind: 'rule',
                    content: '# 分阶段露出类任务规则',
                    preview: '分阶段露出类任务规则',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task_hall_arcadia_th_1')), findsOneWidget);
      expect(find.text('接取到阿卡狄亚'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 3. 接取联动弹窗独立渲染与目标人物/属性奖励编辑零报错
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaAcceptTaskHallDialog(
              characterId: 'char_elena',
              taskId: 'th_1',
              title: '自带-基础露出类任务',
              category: '露出类任务',
              kind: 'rule',
              content: '# 规则',
              accentColor: const Color(0xFFF472B6),
              initialCharactersOverride: const <ArcadiaRoleCharacter>[
                ArcadiaRoleCharacter(id: 'c_main', name: '艾琳娜', role: 'protagonist'),
                ArcadiaRoleCharacter(id: 'c_hans', name: '汉斯', role: 'favorite', relation: '下属'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('好感度 +8'), findsOneWidget);
      expect(find.text('胆量 +8'), findsOneWidget);
      expect(find.byKey(const Key('task_accept_confirm_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('兑换中心点击商品卡片或详情按钮弹出完整道具详情弹窗并支持展开原文零溢出',
        (tester) async {
      tester.view.physicalSize = const Size(340, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const mockWorkshop = <ArcadiaWorkshopItem>[
        ArcadiaWorkshopItem(
          id: 'ws_deflect_1',
          name: '商品: 偏转立场',
          source: 'external',
          authorName: 'zc610873289',
          productCategory: '饰品',
          itemType: '项链',
          quality: '传说',
          tags: <String>['防御', '力场'],
          redeemPrice: 180,
          worldName: '阿卡狄亚原服',
          summary: '阿卡狄亚·流光偏转宝石项链',
          rawContent: '<Item_Name>\n阿卡狄亚·流光偏转宝石项链\n<Core_Effects>\n- 偏转护盾：自动偏转正面物理冲击',
          likesCount: 3,
          package: <String, dynamic>{
            'display': <String, dynamic>{
              'description': '镶嵌着淡蓝折射晶核的精致锁骨链，能够感知高速袭来的动能冲击并自动展开偏转力场。',
            },
            'item': <String, dynamic>{
              'effect': <String>[
                '偏转护盾：自动偏转正面袭来的高速物理攻击',
                '微光示警：遭遇潜藏敌意时晶核发出轻颤',
              ],
            },
            'lore': <String, dynamic>{
              'origin': '由圣罗兰蒂工坊的光学炼金师锻造。',
              'mechanism_usage': '佩戴于颈部即自动绑定，单次过载后需充能 10 分钟。',
            },
          },
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: ArcadiaTerminalView(
              characterId: 'char_elena',
              accentColor: const Color(0xFFF472B6),
              initialTab: 'network',
              bootstrapLoaderOverride: (_, __) async =>
                  _mockFullArcadiaBootstrap(extConnected: true),
              initialWorkshopItemsOverride: mockWorkshop,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切换到兑换中心子页签
      final wsTab = find.text('兑换中心');
      await tester.ensureVisible(wsTab);
      await tester.tap(wsTab);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('arcadia_workshop_card_ws_deflect_1')), findsOneWidget);
      expect(find.byKey(const Key('arcadia_workshop_detail_btn_ws_deflect_1')), findsOneWidget);

      // 点击商品卡片打开详情弹窗
      await tester.tap(find.byKey(const Key('arcadia_workshop_detail_btn_ws_deflect_1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('arcadia_workshop_detail_dialog')), findsOneWidget);
      expect(find.textContaining('自动展开偏转力场'), findsOneWidget);
      expect(find.textContaining('偏转护盾：自动偏转正面袭来的高速物理攻击'), findsOneWidget);
      expect(find.textContaining('佩戴于颈部即自动绑定'), findsOneWidget);
      expect(find.text('展开完整设定原文'), findsOneWidget);

      // 展开完整设定原文并关闭弹窗，零溢出零异常
      await tester.ensureVisible(find.text('展开完整设定原文'));
      await tester.tap(find.text('展开完整设定原文'));
      await tester.pumpAndSettle();
      expect(find.textContaining('<Core_Effects>'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('人物页支持一键设为主角、点击标牌切换主配角定位与编辑弹窗修改定位，窄宽屏均零溢出',
        (tester) async {
      final boot = _mockFullArcadiaBootstrap(extConnected: false);
      ArcadiaSessionState state =
          ArcadiaSessionState.fromJson(Map<String, dynamic>.from(boot['state'] as Map));
      final nonProtag = state.characters.firstWhere((c) => c.role != 'protagonist');
      final origProtag = state.characters.firstWhere((c) => c.role == 'protagonist');
      state = state.copyWith(selectedCharacterId: nonProtag.id);

      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (ctx, setState) {
                return ArcadiaCharacterDetailPanel(
                  state: state,
                  panelBg: const Color(0xFF171321),
                  borderCol: const Color(0xFF2E2640),
                  roseColor: const Color(0xFFE07AA8),
                  goldColor: const Color(0xFFF3C36B),
                  syncingDb: false,
                  onSelectCharacter: (cid) => setState(() {
                    state = state.copyWith(selectedCharacterId: cid);
                  }),
                  onUpdateCharacter: (updated) => setState(() {
                    final list = <ArcadiaRoleCharacter>[];
                    for (final c in state.characters) {
                      if (c.id == updated.id) continue;
                      if (updated.role == 'protagonist' &&
                          c.role == 'protagonist') {
                        list.add(c.copyWith(role: 'major'));
                      } else {
                        list.add(c);
                      }
                    }
                    if (updated.role == 'protagonist') {
                      list.insert(0, updated);
                    } else {
                      list.add(updated);
                    }
                    state = state.copyWith(
                      selectedCharacterId: updated.id,
                      characters: list,
                    );
                  }),
                  onDeleteCharacter: (_) {},
                  onOpenAddCharacter: () {},
                  onOpenBag: (_) {},
                  onSyncFromDatabase: () {},
                  onOpenAiSync: () {},
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 窄栏 320px 下显示「设为主角」与可点击角色定位胶囊，一键将配角提升为唯一主角
      expect(find.byKey(const Key('arcadia_char_set_protagonist_btn')),
          findsOneWidget);
      expect(find.byKey(const Key('arcadia_char_role_switcher')), findsOneWidget);
      await tester.tap(find.byKey(const Key('arcadia_char_set_protagonist_btn')));
      await tester.pumpAndSettle();

      expect(state.characters.first.id, nonProtag.id);
      expect(state.characters.first.role, 'protagonist');
      expect(state.characters.where((c) => c.role == 'protagonist').length, 1);
      expect(
        state.characters.firstWhere((c) => c.id == origProtag.id).role,
        'major',
      );
      expect(find.byKey(const Key('arcadia_char_set_protagonist_btn')),
          findsNothing);
      expect(tester.takeException(), isNull);

      // 2. 点击「编辑资料」弹窗：包含角色定位选择器与锁定开关
      await tester.ensureVisible(find.text('编辑资料'));
      await tester.tap(find.text('编辑资料'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('arcadia_edit_overview_role_dropdown')),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('本地市场支持已收录筛选标签、展示已离线保存的原服物品卡片与详情且窄屏零溢出', (tester) async {
      final cachedItem = ArcadiaWorkshopItem(
        id: 'ext_cached_deflect',
        name: '商品: 偏转立场',
        scope: 'workshop',
        source: 'local_cached',
        authorName: 'zc610873289',
        productCategory: '饰品',
        itemType: '特殊道具',
        quality: '传说',
        pointPrice: 0,
        redeemPrice: 38,
        worldName: '阿卡狄亚原服',
        summary: '外观形态：常态下表现为一条工艺精美的奢华项链。',
        rawContent: '<Item_Name>\n阿卡狄亚·流光偏转宝石项链',
        owned: true,
        package: const <String, dynamic>{
          'item': <String, dynamic>{
            'effect': <String>['自动偏转来袭弹道与物理冲击'],
          },
          'display': <String, dynamic>{
            'description': '外观形态：常态下表现为一条工艺精美的奢华项链，内置微型立场核心。',
          },
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 680,
              child: ArcadiaTerminalView(
                characterId: 'char_vtb',
                accentColor: const Color(0xFFF472B6),
                initialTab: 'network',
                bootstrapLoaderOverride: (_, __) async =>
                    _mockFullArcadiaBootstrap(extConnected: false),
                initialWorkshopItemsOverride: <ArcadiaWorkshopItem>[cachedItem],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切换到兑换中心子页签
      final wsTab = find.text('兑换中心');
      await tester.ensureVisible(wsTab);
      await tester.tap(wsTab);
      await tester.pumpAndSettle();

      // 1. 来源筛选条包含「已收录」按钮，卡片展示「✓ 已保存本地」与「移出本地」，隐藏远程点赞/点踩
      expect(find.byKey(const Key('arcadia_workshop_scope_collected')),
          findsOneWidget);
      expect(find.text('商品: 偏转立场'), findsOneWidget);
      expect(find.text('✓ 已保存本地'), findsOneWidget);
      expect(
        find.byKey(const Key('arcadia_workshop_remove_cache_btn_ext_cached_deflect')),
        findsOneWidget,
      );
      expect(find.text('👍 0'), findsNothing);
      expect(tester.takeException(), isNull);

      // 2. 点击详情按钮，弹出完整离线详情弹窗且展示本地市场徽章
      await tester.tap(
        find.byKey(const Key('arcadia_workshop_detail_btn_ext_cached_deflect')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('arcadia_workshop_detail_dialog')),
          findsOneWidget);
      expect(find.text('✓ 已保存本地市场（离线可用）'), findsOneWidget);
      expect(find.text('自动偏转来袭弹道与物理冲击'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
