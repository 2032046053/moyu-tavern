import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/memory_vault_acu_panels.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/worldbook/domain/worldbook_package.dart';

void main() {
  test('MemoryHitItem supports all five memory vault recall mode labels', () {
    expect(
      const MemoryHitItem(source: 'vault_hybrid', role: 'system', excerpt: 'x')
          .sourceLabel,
      '混合算法召回',
    );
    expect(
      const MemoryHitItem(source: 'vault_classic', role: 'system', excerpt: 'x')
          .sourceLabel,
      '经典表格记忆',
    );
    expect(
      const MemoryHitItem(source: 'vault_vector', role: 'system', excerpt: 'x')
          .sourceLabel,
      '向量语义召回',
    );
    expect(
      const MemoryHitItem(source: 'vault_llm_logic', role: 'system', excerpt: 'x')
          .sourceLabel,
      'LLM逻辑召回',
    );
    expect(
      const MemoryHitItem(source: 'vault_crossfire', role: 'system', excerpt: 'x')
          .sourceLabel,
      '交火高精度召回',
    );
  });

  test('WorldbookEntryModel preserves Skill metadata through toApiJson and copyWith', () {
    const entry = WorldbookEntryModel(
      id: 'e1',
      title: '夜魅·卡蜜拉',
      keywords: '夜魅,卡蜜拉',
      content: '暗夜钟楼的怪盗女王',
      skillSummary: '暗夜钟楼怪盗女王人设',
      triggerWhen: '提及小卡、黑猫小姐或钟楼怪盗时触发',
      skillSource: 'manual',
    );
    final json = entry.toApiJson();
    expect(json['skillSummary'], '暗夜钟楼怪盗女王人设');
    expect(json['triggerWhen'], '提及小卡、黑猫小姐或钟楼怪盗时触发');
    expect(json['skillSource'], 'manual');

    final updated = entry.copyWith(skillSummary: '更新后的简介');
    expect(updated.skillSummary, '更新后的简介');
    expect(updated.triggerWhen, entry.triggerWhen);
  });

  testWidgets('ChatMessageItem displays compressed badge when isHidden is true', (tester) async {
    final msg = ChatMessage(
      id: 'm_hidden_1',
      role: MessageRole.assistant,
      branches: const ['这是一段已经被压入结构化记忆库的早期剧情。'],
      isHidden: true,
      createdAt: DateTime(2026, 12, 29),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.values.first),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ChatMessageItem(
              message: msg,
              characterName: '星野奏',
              accentColor: const Color(0xFFFB7299),
              isLatestAssistant: false,
              prefs: const UiPreferences(),
              onSwipeBranch: (_) {},
              onRegenerate: () {},
              onEdit: (_) {},
              onDelete: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('已压缩入记忆'), findsOneWidget);
  });

  testWidgets('奶·数据库 II 仪表盘、ACU 模板工作台与高级工具在 360px 窄屏与 1440px 桌面均零溢出',
      (tester) async {
    final theme = buildTavernTheme(TavernThemePreset.values.first);
    final dashboard = <String, dynamic>{
      'api': {'ready': true, 'badge': '已配置', 'detail': '当前填表通道：酒馆主连接'},
      'tableUpdate': {'ready': true, 'badge': '已加载 24 张表', 'detail': '模板：Aphrodite_Beta_0_5'},
      'sqlMode': {'ready': true, 'badge': 'SQLite 已就绪 (24/24)', 'detail': '全部 DDL 校验通过'},
      'vector': {'ready': true, 'badge': '未启用', 'detail': '当前召回模式用不到向量服务'},
      'runtimeLogs': {'ready': true, 'badge': '无报错', 'detail': '无 Error 级别日志'},
    };
    final config = <String, dynamic>{
      'masterEnabled': true,
      'autoExtract': true,
      'silentMode': false,
      'showStatusHud': true,
      'showRealWorkDetail': false,
      'zeroTkMode': false,
      'streamFill': true,
      'plotAdvanceEnabled': true,
      'storageEngine': 'sqlite',
      'acuTemplateName': 'Aphrodite_Beta_0_5',
    };
    final acuSheets = <String, dynamic>{
      'mate': {'type': 'chatSheets', 'version': 2},
      'sheet_shijie': {
        'uid': 'sheet_shijie',
        'name': '世界',
        'sourceData': {
          'note': '记录当前世界地点与时间',
          'ddl': 'CREATE TABLE shijie (row_id INTEGER PRIMARY KEY, cur_time TEXT);',
        },
        'content': [
          ['row_id', '当前地点', '当前时间', '天气'],
          ['1', '樱花庭院', '2026-04-01 09:00', '晴'],
        ],
        'updateConfig': {'updateFrequency': -1},
        'exportConfig': {'injectIntoWorldbook': true},
      },
      'sheet_paisheng': {
        'uid': 'sheet_paisheng',
        'name': '派生',
        'sourceData': {'note': '脚本派生表', 'ddl': 'CREATE TABLE paisheng (row_id INTEGER PRIMARY KEY);'},
        'content': [
          ['row_id', '饱食度', '饮水度'],
        ],
        'updateConfig': {'updateFrequency': 0},
        'exportConfig': {'injectIntoWorldbook': false},
      },
    };
    final acuSummary = <Map<String, dynamic>>[
      {
        'uid': 'sheet_shijie',
        'name': '世界',
        'sqlTable': 'shijie',
        'rowCount': 1,
        'scriptManaged': false,
        'injectIntoWorldbook': true,
      },
      {
        'uid': 'sheet_paisheng',
        'name': '派生',
        'sqlTable': 'paisheng',
        'rowCount': 0,
        'scriptManaged': true,
        'injectIntoWorldbook': false,
      },
    ];

    String? toggledKey;
    bool? toggledVal;

    for (final size in const [Size(360, 760), Size(1440, 900)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. 仪表盘（运行概览 + 8 大开关）
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => MemoryVaultDashboardPane(
                tokens: ctx.tavernTokens,
                accentColor: const Color(0xFF34D399),
                config: config,
                dashboard: dashboard,
                busy: false,
                onToggleSwitch: (k, v) {
                  toggledKey = k;
                  toggledVal = v;
                },
                onNavigateSection: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('运行概览'), findsOneWidget);
      expect(find.text('启用数据库接管'), findsOneWidget);
      expect(find.text('0TK 占用模式'), findsOneWidget);
      expect(tester.takeException(), isNull);

      if (size.width >= 1000) {
        await tester.tap(find.text('0TK 占用模式'));
        await tester.pump();
        expect(toggledKey, 'zeroTkMode');
        expect(toggledVal, isTrue);
      }

      // 2. ACU 模板工作台（导入模板 + 导入脚本包 + 24表可视化编辑器）
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: MemoryVaultAcuWorkbenchPane(
                  tokens: ctx.tavernTokens,
                  accentColor: const Color(0xFF34D399),
                  config: config,
                  acuSheets: acuSheets,
                  acuSummary: acuSummary,
                  ddlStatus: const {'ready': true, 'totalTables': 2, 'validDdlTables': 2},
                  templatePresets: const [
                    {'id': 'tpl_1', 'name': 'Aphrodite_Beta_0_5', 'tableCount': 24},
                  ],
                  busy: false,
                  onImportTemplateFile: () {},
                  onImportHelperScriptFile: () {},
                  onExportTemplate: () {},
                  onApplyPreset: (_) {},
                  onDeletePreset: (_) {},
                  onTriggerSqlFill: ({required bool initOnly, List<String>? targetUids}) {},
                  onMutateRow: (s, op, {int? rowIndex, Map<String, dynamic>? data}) async {},
                  onUpdateSheetMeta: (s, p) async {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('导入数据库模板 (.json)'), findsOneWidget);
      expect(find.text('导入配套脚本包 (.json)'), findsOneWidget);
      expect(find.text('樱花庭院'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 3. 高级工具（SQLite 调试控制台 + 运行日志）
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => MemoryVaultAdvancedToolsPane(
                tokens: ctx.tavernTokens,
                accentColor: const Color(0xFF34D399),
                runtimeLogs: const [
                  {
                    'ts': '2026-12-29T06:00:00Z',
                    'level': 'info',
                    'stage': 'template_import',
                    'message': '已载入 Aphrodite_Beta_0_5（24 张表全部 DDL 校验通过）',
                  },
                ],
                acuSummary: acuSummary,
                busy: false,
                onRunSql: (sql, allowWrite) async => const {
                  'ok': true,
                  'executed': 1,
                  'failed': 0,
                  'changedTables': [],
                  'selectResults': [],
                },
                onClearLogs: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('SQLite 沙箱调试控制台'), findsOneWidget);
      expect(find.text('运行日志 (1)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
