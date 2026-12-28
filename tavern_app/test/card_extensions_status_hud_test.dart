import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/presentation/widgets/card_status_hud_sheet.dart';

CardStatusBundle _sampleDaniaBundle() {
  return CardStatusBundle.fromJson(<String, dynamic>{
    'chatId': 'chat_dania_1',
    'characterId': 'char_dania_1',
    'characterName': '达妮娅',
    'hasCardHud': true,
    'enabled': true,
    'initialized': true,
    'version': 3,
    'statData': <String, dynamic>{
      '好感度': <dynamic>[68, '还在适应醒来后的日常'],
      '怀孕状态': '未怀孕',
      '心里话': '他是不是又看出来我在逞强了。',
      '场景读数': <String, dynamic>{
        '日期': '2026-06-04',
        '时刻': '08:30',
        '地点': '星炬学院医务室',
      },
      '生理周期': <String, dynamic>{
        '阶段': '卵泡期',
        '天数': '第 8 天',
        '身体状态': '身体正在重新稳定，精神比刚醒来时轻一点，但仍不太愿意承认自己需要休息',
      },
      '今日着装': <String, dynamic>{
        '上衣': '学院制式白衬衫',
        '外套': '深蓝针织开衫',
        '下装': '格纹百褶裙',
        '袜子': '白色中筒袜',
        '鞋子': '帆布鞋',
        '饰品': '黑色小熊胸针',
      },
    },
    'initData': <String, dynamic>{
      '好感度': <dynamic>[60, '初始值'],
      '心里话': '初始心里话',
    },
    'lastDiff': <Map<String, dynamic>>[
      <String, dynamic>{
        'path': '好感度',
        'label': '好感度',
        'op': 'add',
        'summary': '好感度: 68',
      },
      <String, dynamic>{
        'path': '场景读数/地点',
        'label': '地点',
        'op': 'replace',
        'summary': '地点: 星炬学院医务室',
      },
    ],
    'lastAnalysis': '玩家递来温水，达妮娅紧绷的情绪明显缓和。',
    'history': <Map<String, dynamic>>[
      <String, dynamic>{'version': 2, 'summary': '好感度: 65'},
      <String, dynamic>{'version': 3, 'summary': '好感度: 68 | 地点: 星炬学院医务室'},
    ],
    'hasHtmlWidget': false,
    'latestHtmlTitle': '达妮娅状态栏',
    'sandboxBaseUrl': '',
    'bundle': <String, dynamic>{
      'worldbookCount': 18,
      'regexCount': 6,
      'syncedRegexCount': 4,
      'htmlStatusRegexCount': 1,
      'scriptCount': 1,
      'buttonCount': 1,
      'hasMvu': true,
      'hasDepthPrompt': true,
      'depthPrompt': <String, dynamic>{
        'prompt': '保持角色柔和慵懒的口吻',
        'depth': 2,
        'role': 'system',
      },
      'scriptButtons': <Map<String, dynamic>>[
        <String, dynamic>{
          'scriptId': 'dania_hud',
          'scriptName': '达妮娅状态脚本',
          'name': '状态栏',
        },
      ],
      'scripts': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'dania_hud',
          'name': '达妮娅状态脚本',
          'enabled': true,
          'info': '提供底部状态栏面板与快捷按钮',
          'buttons': <Map<String, dynamic>>[
            <String, dynamic>{'name': '状态栏', 'visible': true},
          ],
        },
      ],
    },
  });
}

void main() {
  test('CharacterCardImportResult 汇总配套世界书、角色正则、脚本与 MVU 状态栏', () {
    const dummyChar = CharacterCardModel(
      id: 'char_dania',
      name: '达妮娅',
      title: '星炬学院学生',
      tagline: '若能以谎言缝补心脏',
      tags: <String>['状态栏'],
      openingMessage: '光有点刺眼。',
      systemPersona: '达妮娅',
      initialLocation: '星炬学院医务室',
      initialAffinity: 65,
      themeColors: <Color>[Color(0xFF1F163D), Color(0xFF392363)],
      accentColor: Color(0xFFFB7299),
      lorebookCount: 18,
      lastMessagePreview: '光有点刺眼。',
      lastActiveLabel: '刚刚',
    );
    const res = CharacterCardImportResult(
      character: dummyChar,
      worldbookId: 'wb_1',
      worldbookTitle: '达妮娅世界书',
      worldbookEntries: 18,
      importedRegexCount: 6,
      importedScriptCount: 1,
      hasMvu: true,
      hasFrontendStatusBar: true,
      scriptButtons: <String>['状态栏'],
    );
    final summary = res.buildImportSummary(dummyChar.name);
    expect(summary, contains('达妮娅世界书'));
    expect(summary, contains('角色正则 6 条'));
    expect(summary, contains('卡内脚本 1 个'));
    expect(summary, contains('状态栏/变量引擎已就绪'));
    expect(summary.contains('·'), isFalse);
  });

  testWidgets('CardStatusQuickBar 在 360px 窄屏渲染零溢出，支持收起与展开', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    var collapsed = false;
    var openedPanel = false;
    String? clickedBtn;
    final bundle = _sampleDaniaBundle();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.starlightOracle),
        home: StatefulBuilder(
          builder: (context, setSt) => Scaffold(
            body: Center(
              child: CardStatusQuickBar(
                bundle: bundle,
                accentColor: const Color(0xFFFB7299),
                collapsed: collapsed,
                onToggleCollapsed: () => setSt(() => collapsed = !collapsed),
                onOpenStatusPanel: () => openedPanel = true,
                onOpenScriptButton: (b) => clickedBtn = b.name,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主角状态'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('状态栏'), findsOneWidget);

    await tester.tap(find.byKey(const Key('card_status_primary_pill')));
    await tester.pump();
    expect(openedPanel, isTrue);

    await tester.tap(find.byKey(const Key('card_script_btn_dania_hud_状态栏')));
    await tester.pump();
    expect(clickedBtn, '状态栏');

    await tester.tap(find.byKey(const Key('card_status_collapse_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('card_status_reopen_chip')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final viewport in <Size>[const Size(360, 760), const Size(1280, 820)]) {
    testWidgets(
      'CardStatusHudDialog 在 ${viewport.width.toInt()}x${viewport.height.toInt()} 下完整展示分组状态栏与卡内扩展且零溢出',
      (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final bundle = _sampleDaniaBundle();
        var syncedCalls = 0;
        var resetCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => showCardStatusHudDialog(
                      context: context,
                      initialBundle: bundle,
                      accentColor: const Color(0xFFFB7299),
                      userName: '旅人',
                      onSaveStatus: ({
                        bool? enabled,
                        Map<String, dynamic>? statData,
                        bool resetToInit = false,
                      }) async {
                        if (resetToInit) resetCalls++;
                        return bundle;
                      },
                      onSyncCardRegex: () async {
                        syncedCalls++;
                        return 2;
                      },
                    ),
                    child: const Text('打开状态栏'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开状态栏'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('card_status_hud_dialog')), findsOneWidget);
        expect(find.text('心里话'), findsOneWidget);
        expect(find.text('他是不是又看出来我在逞强了。'), findsOneWidget);
        expect(find.text('场景读数'), findsOneWidget);
        expect(find.text('星炬学院医务室'), findsOneWidget);
        expect(find.text('未怀孕'), findsOneWidget);
        expect(find.text('68'), findsOneWidget);

        // 点击「重置初始值」回调触发
        await tester.tap(find.byKey(const Key('card_status_reset_init_btn')));
        await tester.pumpAndSettle();
        expect(resetCalls, 1);

        // 切到「卡内扩展」标签并同步正则
        await tester.tap(find.text('卡内扩展'));
        await tester.pumpAndSettle();
        expect(find.textContaining('角色卡内置正则（6 条）'), findsOneWidget);
        expect(find.textContaining('卡内酒馆助手脚本（1 个）'), findsOneWidget);

        await tester.tap(find.byKey(const Key('card_sync_regex_btn')));
        await tester.pumpAndSettle();
        expect(syncedCalls, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
