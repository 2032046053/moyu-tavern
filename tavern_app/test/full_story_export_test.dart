import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/domain/chat_novel_exporter.dart';
import 'package:tavern_app/features/chat/domain/chat_studio_models.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_rp_tools_sheets.dart';

ChatMessage _msg(
  String id, {
  MessageRole role = MessageRole.assistant,
  required String content,
  String? speakerName,
  CharacterStatusData? statusData,
}) {
  return ChatMessage(
    id: id,
    role: role,
    branches: <String>[content],
    activeBranchIndex: 0,
    speakerName: speakerName,
    statusData: statusData,
    createdAt: DateTime.utc(2026, 12, 29, 10, 0),
  );
}

void main() {
  group('全量剧情导出引擎回归测试', () {
    test('应正确清洗未闭合思维链、story_state、mvu 与 img_prompt 标签', () {
      const raw =
          '<thinking>草稿内容</thinking>\n「今晚的月色很温柔。」\n<story_state>{"gold":10}</story_state>\n<img_prompt>moonlit night</img_prompt>\n<reasoning>未闭合尾巴';
      final cleaned = ChatNovelExporter.cleanMessageText(raw);
      expect(cleaned, '「今晚的月色很温柔。」');
    });

    test('HTML / Markdown / TXT / JSONL 均应保留群聊真实发言人名称，并支持区间截取与多世界线分卷', () {
      final msgs = <ChatMessage>[
        _msg('m1', role: MessageRole.user, content: '大家晚上好！'),
        _msg(
          'm2',
          content: '「欢迎回到酒馆。」',
          speakerName: '副角色·霜刃',
          statusData: const CharacterStatusData(
            timeText: '深夜 23:00',
            location: '星穹酒馆吧台',
            mood: '微醺',
            affinity: 80,
            innerThought: '',
          ),
        ),
        _msg('m3', content: '「今天准备了特调。」', speakerName: '主角色·星野奏'),
      ];

      final md = ChatNovelExporter.buildMarkdown(
        bookTitle: '群聊夜话',
        characterName: '主角色·星野奏',
        userName: '测试旅人',
        messages: msgs,
        includeSceneMeta: true,
      );
      expect(md, contains('共 3 幕'));
      expect(md, contains('副角色·霜刃（深夜 23:00 · 星穹酒馆吧台）'));
      expect(md, contains('主角色·星野奏'));

      final txt = ChatNovelExporter.buildPlainText(
        bookTitle: '群聊夜话',
        characterName: '主角色·星野奏',
        userName: '测试旅人',
        messages: msgs,
        startFloor: 2,
        endFloor: 2,
      );
      expect(txt, contains('共 1 幕'));
      expect(txt, contains('副角色·霜刃'));
      expect(txt, isNot(contains('大家晚上好！')));

      final html = ChatNovelExporter.buildStyledHtml(
        bookTitle: '双线合集',
        characterName: '主角色·星野奏',
        userName: '测试旅人',
        messages: msgs,
        volumes: <NovelExportVolume>[
          NovelExportVolume(
            id: 'main',
            name: '主线剧情',
            isActive: true,
            messages: msgs.sublist(0, 2),
          ),
          NovelExportVolume(
            id: 'wl2',
            name: '支线IF',
            messages: msgs.sublist(2),
          ),
        ],
        includeSceneMeta: true,
      );
      expect(html, contains('卷 1 · 主线剧情'));
      expect(html, contains('卷 2 · 支线IF'));
      expect(html, contains('快速目录跳转'));
      expect(html, contains('深夜 23:00 · 星穹酒馆吧台'));
      expect(html, contains('副角色·霜刃'));
    });

    testWidgets('全量导出弹窗应自动拉取云端全量剧情、展示多世界线选择器且关闭零报错', (tester) async {
      final loaded = List<ChatMessage>.generate(
        10,
        (i) => _msg('local_$i', content: '已加载第 ${i + 1} 幕'),
      );
      final cloudAll = List<ChatMessage>.generate(
        120,
        (i) => _msg('cloud_$i', content: '云端完整第 ${i + 1} 幕'),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showChatNovelExportDialog(
                      context: ctx,
                      characterName: '星野奏',
                      userName: '旅人',
                      messages: loaded,
                      totalMessages: 120,
                      onLoadFullExport: ({String? worldlineId}) async {
                        return ChatFullExportPayload(
                          characterName: '星野奏',
                          playerName: '旅人',
                          activeWorldlineId: 'main',
                          selectedWorldlineId: worldlineId ?? 'main',
                          selectedWorldlineName: '当前主线',
                          totalMessages: cloudAll.length,
                          messages: cloudAll,
                          worldlines: const <WorldlineNodeModel>[
                            WorldlineNodeModel(
                              id: 'main',
                              name: '当前主线',
                              tag: '',
                              summary: '',
                              colorHex: '#FB7299',
                              forkFromSeq: 0,
                              depth: 0,
                              isActive: true,
                              messageCount: 120,
                            ),
                            WorldlineNodeModel(
                              id: 'wl_if',
                              name: '支线结局',
                              tag: 'IF',
                              summary: '',
                              colorHex: '#8B5CF6',
                              forkFromSeq: 30,
                              depth: 1,
                              isActive: false,
                              messageCount: 45,
                            ),
                          ],
                        );
                      },
                    );
                  },
                  child: const Text('打开导出'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开导出'));
      await tester.pumpAndSettle();

      expect(find.textContaining('已就绪全量剧情：共 120 幕'), findsOneWidget);
      expect(find.textContaining('已自动补齐未加载的 110 幕早期剧情'), findsOneWidget);
      expect(find.text('选择导出世界线'), findsOneWidget);
      expect(find.text('立即导出全部'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
