import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/domain/chat_novel_exporter.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_rp_tools_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/regex_workshop_sheet.dart';

void main() {
  group('SillyTavern .jsonl 聊天存档无损序列化与本地预检测试', () {
    test('buildSillyTavernJsonl 完整保留多分支 swipes 与 swipe_id 且可被 previewJsonlStats 精确解析', () {
      final msgs = <ChatMessage>[
        ChatMessage(
          id: 'm1',
          role: MessageRole.assistant,
          branches: const ['分支一：月色微凉。', '分支二：灯火通明。'],
          activeBranchIndex: 1,
          createdAt: DateTime.utc(2026, 12, 28, 12, 0),
        ),
        ChatMessage(
          id: 'm2',
          role: MessageRole.user,
          branches: const ['给我倒一杯热茶。'],
          activeBranchIndex: 0,
          createdAt: DateTime.utc(2026, 12, 28, 12, 1),
        ),
      ];

      final raw = ChatNovelExporter.buildSillyTavernJsonl(
        characterName: '白露',
        userName: '旅人',
        messages: msgs,
      );
      final lines = raw.trim().split('\n');
      expect(lines.length, 3);
      final header = jsonDecode(lines[0]) as Map<String, dynamic>;
      expect(header['character_name'], '白露');
      expect(header['user_name'], '旅人');

      final firstMsg = jsonDecode(lines[1]) as Map<String, dynamic>;
      expect(firstMsg['is_user'], isFalse);
      expect(firstMsg['swipe_id'], 1);
      expect((firstMsg['swipes'] as List).length, 2);
      expect(firstMsg['mes'], '分支二：灯火通明。');

      final preview = ChatNovelExporter.previewJsonlStats(raw);
      expect(preview, isNotNull);
      expect(preview!.turnCount, 2);
      expect(preview.swipeCount, 3);
      expect(preview.characterName, '白露');
      expect(preview.firstSnippet, contains('灯火通明'));
    });

    test('previewJsonlStats 同时兼容 JSON 数组与带 UTF-8 BOM 的记录', () {
      final jsonArr =
          '\ufeff${jsonEncode([{'role': 'assistant', 'content': '第一句'}, {'role': 'user', 'content': '第二句'}])}';
      final preview = ChatNovelExporter.previewJsonlStats(jsonArr);
      expect(preview, isNotNull);
      expect(preview!.turnCount, 2);
      expect(preview.swipeCount, 2);
    });
  });

  group('导入 .jsonl 弹窗与正则工坊全端 UI 回归测试', () {
    testWidgets('showImportChatJsonlDialog 实时预览条数与分支并在窄屏/桌面零溢出', (tester) async {
      String? importedContent;
      String? importedMode;

      for (final size in const [Size(360, 780), Size(1280, 860)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showImportChatJsonlDialog(
                        context: ctx,
                        characterName: '白露',
                        onImport: ({
                          required String content,
                          required String mode,
                          required String worldlineName,
                          required String filename,
                        }) async {
                          importedContent = content;
                          importedMode = mode;
                          return (
                            ok: true,
                            importedCount: 2,
                            swipeCount: 3,
                            message: '已成功导入 2 幕对话（含 3 个分支）',
                          );
                        },
                      );
                    },
                    child: const Text('打开导入'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开导入'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('import_chat_jsonl_dialog')), findsOneWidget);

        const sample =
            '{"user_name":"旅人","character_name":"白露"}\n'
            '{"name":"白露","is_user":false,"mes":"开篇","swipes":["开篇","备选"],"swipe_id":0}\n'
            '{"name":"旅人","is_user":true,"mes":"你好"}';

        await tester.enterText(
          find.byKey(const Key('import_jsonl_text_field')),
          sample,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('import_jsonl_preview_card')), findsOneWidget);
        expect(find.textContaining('已解析 2 幕对话'), findsOneWidget);
        expect(find.textContaining('共 3 个分支'), findsOneWidget);

        await tester.tap(find.byKey(const Key('import_jsonl_confirm_btn')));
        await tester.pumpAndSettle();

        expect(importedContent, sample);
        expect(importedMode, 'new_worldline');
        expect(tester.takeException(), isNull);
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('showRegexWorkshopDialog 规则创建、层分离展示与双层实时测试在窄屏/桌面零溢出',
        (tester) async {
      final store = <UserRegexScriptModel>[
        const UserRegexScriptModel(
          id: 'urx_init_1',
          scriptName: '隐藏注释块',
          findRegex: r'/<note>[\s\S]*?<\/note>/gi',
          replaceString: '',
          markdownOnly: true,
          promptOnly: false,
          scope: 'global',
        ),
      ];

      for (final size in const [Size(360, 780), Size(1280, 860)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showRegexWorkshopDialog(
                        context: ctx,
                        characterId: 'char_fox',
                        characterName: '霜狐',
                        userName: '旅人',
                        accentColor: const Color(0xFFFB7299),
                        onLoadScripts: (_) async =>
                            List<UserRegexScriptModel>.from(store),
                        onSaveScripts: (next) async {
                          store
                            ..clear()
                            ..addAll(next);
                          return List<UserRegexScriptModel>.from(store);
                        },
                        onTestScripts: ({
                          required String sampleText,
                          required List<UserRegexScriptModel> scripts,
                          required int placement,
                          required String charName,
                          required String userName,
                        }) async {
                          return <String, dynamic>{
                            'validRegex': true,
                            'error': '',
                            'before': sampleText,
                            'displayAfter': '「你好，旅人，今晚的风很轻。」',
                            'promptAfter': sampleText,
                            'changedDisplay': true,
                            'changedPrompt': false,
                          };
                        },
                      );
                    },
                    child: const Text('打开正则工坊'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开正则工坊'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('regex_workshop_dialog')), findsOneWidget);
        expect(find.byKey(const Key('regex_rule_card_urx_init_1')), findsOneWidget);
        expect(find.text('仅展示层 (保缓存)'), findsOneWidget);

        // 切到双层实时测试沙盒并运行测试
        await tester.tap(find.text('双层实时测试沙盒'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('regex_run_test_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('regex_test_display_output')), findsOneWidget);
        expect(find.byKey(const Key('regex_test_prompt_output')), findsOneWidget);
        expect(find.textContaining('未改动（保护 KV-Cache）'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byIcon(Icons.close_rounded));
        await tester.pumpAndSettle();
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });
}
