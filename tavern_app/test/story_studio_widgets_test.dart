import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/domain/chat_studio_models.dart';
import 'package:tavern_app/features/chat/presentation/widgets/context_compiler_and_state_sheets.dart';
import 'package:tavern_app/features/chat/presentation/widgets/worldline_and_group_sheets.dart';

void main() {
  group('四合一顶级剧情工坊前端组件验收测试', () {
    testWidgets('StoryStateDiffBadge 正确展示变更摘要并响应点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: Scaffold(
            body: StoryStateDiffBadge(
              diffs: const [
                StoryStateDiffItem(
                  key: 'trust',
                  label: '信任度',
                  summary: '信任度 50 → 58 (+8)',
                ),
                StoryStateDiffItem(
                  key: 'inventory',
                  label: '道具',
                  summary: '获得「黄铜钥匙」',
                ),
                StoryStateDiffItem(
                  key: 'location',
                  label: '地点',
                  summary: '地点 → 钟楼',
                ),
              ],
              accentColor: Colors.pinkAccent,
              onTap: () => tapped = true,
            ),
          ),
        ),
      );

      expect(find.textContaining('信任度 50 → 58'), findsOneWidget);
      expect(find.textContaining('黄铜钥匙'), findsOneWidget);
      await tester.tap(find.byType(StoryStateDiffBadge));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('上下文编译器工作台可模拟 32K 窗口并保存配置', (tester) async {
      int? lastSimulatedLimit;
      ContextCompilerConfig? savedConfig;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  showContextCompilerDialog(
                    context: context,
                    characterName: '林晚',
                    accentColor: Colors.pinkAccent,
                    onCompile: ({simulateLimitTokens, previewConfig}) async {
                      lastSimulatedLimit = simulateLimitTokens;
                      return CompiledPromptAst(
                        targetLimitTokens: simulateLimitTokens ?? 131072,
                        usedTokens: 1280,
                        excludedTokens: 0,
                        droppedTokens: 0,
                        utilization: 0.01,
                        categoryBreakdown: const {'character': 600, 'history': 680},
                        blocks: const [
                          CompiledPromptBlock(
                            blockId: 'character_card',
                            sourceType: 'character',
                            title: '角色设定 · 林晚',
                            role: 'system',
                            tokenCount: 600,
                            priority: 100,
                            locked: true,
                            excluded: false,
                            truncated: false,
                            canExclude: false,
                            preview: '温柔聪慧的酒馆主理人',
                          ),
                          CompiledPromptBlock(
                            blockId: 'worldbook_dynamic',
                            sourceType: 'worldbook_dynamic',
                            title: '动态世界书（2 条）',
                            role: 'system',
                            tokenCount: 280,
                            priority: 86,
                            locked: false,
                            excluded: false,
                            truncated: false,
                            preview: '钟楼隐藏设定',
                          ),
                        ],
                        config: previewConfig ?? const ContextCompilerConfig(),
                      );
                    },
                    onSaveConfig: (cfg) async {
                      savedConfig = cfg;
                      return CompiledPromptAst(
                        targetLimitTokens: 131072,
                        usedTokens: 1280,
                        excludedTokens: 0,
                        droppedTokens: 0,
                        utilization: 0.01,
                        categoryBreakdown: const {'character': 600},
                        blocks: const [],
                        config: cfg,
                      );
                    },
                  );
                },
                child: const Text('打开编译器'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开编译器'));
      await tester.pumpAndSettle();

      expect(find.textContaining('上下文编译器'), findsOneWidget);
      expect(find.text('角色设定 · 林晚'), findsOneWidget);

      await tester.tap(find.text('32K'));
      await tester.pumpAndSettle();
      expect(lastSimulatedLimit, 32768);

      await tester.tap(find.text('保存并应用到本会话'));
      await tester.pumpAndSettle();
      expect(savedConfig, isNotNull);
    });

    testWidgets('剧情状态档案支持查看版本历史与一键回溯', (tester) async {
      int? rolledBackVersion;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  showStoryStateStudioDialog(
                    context: context,
                    characterName: '林晚',
                    accentColor: Colors.teal,
                    onFetchState: () async => const StoryStateModel(
                      version: 3,
                      trust: 76,
                      location: '天台雨夜',
                      inventory: ['银色怀表'],
                      activeQuests: ['解开钟楼谜题'],
                      history: [
                        StoryStateHistoryEntry(
                          version: 2,
                          timestamp: '2026-12-15T01:00:00Z',
                          source: 'ai',
                          diff: [
                            StoryStateDiffItem(
                              key: 'trust',
                              label: '信任度',
                              summary: '信任度 50 → 76 (+26)',
                            ),
                          ],
                        ),
                      ],
                    ),
                    onUpdateState: (_) async => const StoryStateModel(version: 4),
                    onRollbackVersion: (v) async {
                      rolledBackVersion = v;
                      return const StoryStateModel(version: 4, trust: 76);
                    },
                  );
                },
                child: const Text('打开状态档案'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开状态档案'));
      await tester.pumpAndSettle();

      expect(find.text('银色怀表'), findsOneWidget);
      await tester.tap(find.textContaining('版本变更历史'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('回溯至此版本'));
      await tester.pumpAndSettle();
      expect(rolledBackVersion, 2);
    });

    testWidgets('多角色群聊席位条支持 @点名 与导演一键接话', (tester) async {
      String? toggledId;
      var directorTriggered = false;
      var settingsOpened = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.bilibiliSakura),
          home: Scaffold(
            body: GroupTheaterSeatStrip(
              config: const GroupTheaterConfig(
                enabled: true,
                turnPolicy: GroupTurnPolicy.contextual,
                members: [
                  GroupMemberInfo(id: 'c1', name: '林晚', isPrimary: true),
                  GroupMemberInfo(id: 'c2', name: '星野奏'),
                ],
              ),
              selectedMentionIds: const {'c2'},
              accentColor: Colors.pinkAccent,
              onToggleMention: (id) => toggledId = id,
              onOpenGroupSettings: () => settingsOpened = true,
              onTriggerDirectorTurn: () => directorTriggered = true,
            ),
          ),
        ),
      );

      expect(find.textContaining('星野奏'), findsOneWidget);
      await tester.tap(find.textContaining('星野奏'));
      await tester.pump();
      expect(toggledId, 'c2');

      await tester.tap(find.byIcon(Icons.record_voice_over_rounded));
      await tester.pump();
      expect(directorTriggered, isTrue);

      await tester.tap(find.byIcon(Icons.tune_rounded));
      await tester.pump();
      expect(settingsOpened, isTrue);
    });

    testWidgets('世界线分支树弹窗支持查看树节点与发起双线并排对比合并', (tester) async {
      String? mergedSource;
      int? mergedSeq;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.starlightOracle),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  showWorldlineTreeDialog(
                    context: context,
                    characterName: '林晚',
                    accentColor: Colors.purpleAccent,
                    onFetchTree: () async => const [
                      WorldlineNodeModel(
                        id: 'main',
                        name: '当前主线',
                        tag: '主线',
                        summary: '原初线',
                        messageCount: 4,
                        isActive: true,
                      ),
                      WorldlineNodeModel(
                        id: 'wl_dark',
                        name: '暗夜推理线',
                        tag: '悬疑',
                        summary: '第2楼分叉',
                        parentWorldlineId: 'main',
                        forkFromSeq: 2,
                        messageCount: 3,
                        depth: 1,
                      ),
                    ],
                    onCreateFork: ({
                      required String name,
                      required String tag,
                      required String summary,
                      String? forkFromMessageId,
                      bool switchImmediately = true,
                    }) async =>
                        const [],
                    onSwitchWorldline: (_) async {},
                    onDiffWorldlines: (l, r) async => const WorldlineDiffResult(
                      leftName: '当前主线',
                      rightName: '暗夜推理线',
                      forkSeq: 2,
                      commonPrefixCount: 1,
                      divergenceCount: 1,
                      rows: [
                        WorldlineDiffRow(
                          seq: 2,
                          status: 'changed',
                          leftRole: 'assistant',
                          leftContent: '主线回复内容',
                          rightRole: 'assistant',
                          rightContent: '暗夜线高光回复内容',
                        ),
                      ],
                    ),
                    onMergeNodeToActive: (src, seq) async {
                      mergedSource = src;
                      mergedSeq = seq;
                    },
                    onDeleteWorldline: (_) async => const [],
                  );
                },
                child: const Text('打开世界线树'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开世界线树'));
      await tester.pumpAndSettle();

      expect(find.text('暗夜推理线'), findsOneWidget);
      await tester.tap(find.text('双线并排对比 (Diff)'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('开始并排对比'));
      await tester.pumpAndSettle();
      expect(find.text('暗夜线高光回复内容'), findsOneWidget);

      await tester.tap(find.text('带回当前主线').last);
      await tester.pumpAndSettle();
      expect(mergedSource, 'wl_dark');
      expect(mergedSeq, 2);
    });

    test('CharacterCardModel 辅助校验（确保与群聊弹窗兼容）', () {
      const char = CharacterCardModel(
        id: 'c1',
        name: '林晚',
        title: '酒馆老板',
        tagline: '欢迎',
        tags: ['温柔'],
        openingMessage: 'hi',
        systemPersona: 'persona',
        initialLocation: '酒馆',
        initialAffinity: 60,
        themeColors: [Colors.black, Colors.purple, Colors.indigo],
        accentColor: Colors.pinkAccent,
        lorebookCount: 0,
        lastMessagePreview: '',
        lastActiveLabel: '',
      );
      expect(char.name, '林晚');
    });
  });
}
