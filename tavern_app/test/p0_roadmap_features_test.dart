import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_inspiration_and_lore_sheets.dart';
import 'package:tavern_app/features/worldbook/domain/worldbook_package.dart';
import 'package:tavern_app/features/worldbook/presentation/widgets/worldbook_simulator_dialog.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: buildTavernTheme(TavernThemePreset.values.first),
    home: Scaffold(body: child),
  );
}

void main() {
  test('WorldbookSimulationResult, ChatCostEstimate, and MemoryHitItem parse JSON', () {
    final sim = WorldbookSimulationResult.fromJson({
      'matchedEntries': [
        {
          'id': 'e1',
          'title': '银月酒馆',
          'zone': 'dynamic',
          'matchedKeyword': '酒馆',
          'recursionDepth': 1,
          'tokens': 42,
          'chars': 80,
          'excerpt': '银月酒馆每晚十点供应星尘麦酒。',
        }
      ],
      'skippedEntries': const [],
      'staticCount': 0,
      'dynamicCount': 1,
      'totalEntries': 1,
      'estimatedTokens': 42,
      'tokenBudget': 2048,
    });
    expect(sim.matchedEntries.length, 1);
    expect(sim.matchedEntries.first.recursionDepth, 1);

    final est = ChatCostEstimate.fromJson({
      'isMetered': true,
      'channelMode': 'official',
      'modelDisplayName': 'Gemini 2.5 Flash',
      'label': '官方计量',
      'estimatedInputTokens': 1850,
      'estimatedMaxOutputTokens': 2048,
      'minCost': 0.002,
      'maxCost': 0.015,
      'reserveAmount': 0.015,
      'walletBalance': 10.0,
      'canAfford': true,
    });
    expect(est.isMetered, isTrue);
    expect(est.estimatedInputTokens, 1850);

    final mem = MemoryHitItem.fromJson({
      'source': 'semantic',
      'role': 'assistant',
      'excerpt': '约定在钟楼见面并带上铜钥匙。',
      'score': 0.78,
    });
    expect(mem.sourceLabel, '语义召回');
    expect(mem.score, 0.78);
  });

  testWidgets('WorldbookSimulatorDialog runs simulation and renders matched entries',
      (tester) async {
    const book = WorldbookPackageModel(
      id: 'wb_test',
      title: '测试世界书',
      author: '作者',
      summary: '摘要',
      coverAsset: '',
      accentColor: Color(0xFFFB7299),
      tags: ['测试'],
      downloadsCount: 1,
      entries: [
        WorldbookEntryModel(
          id: 'e1',
          title: '银月酒馆',
          keywords: '酒馆',
          content: '每晚十点供应星尘麦酒。',
        ),
      ],
    );

    await tester.pumpWidget(_wrapApp(
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => showWorldbookSimulatorDialog(
            context,
            book: book,
            onSimulate: ({
              required scanText,
              required bookLoadMode,
              required maxRecursionDepth,
              required tokenBudget,
            }) async {
              return const WorldbookSimulationResult(
                matchedEntries: [
                  WorldbookSimulatedEntry(
                    id: 'e1',
                    title: '银月酒馆',
                    zone: 'dynamic',
                    matchedKeyword: '酒馆',
                    recursionDepth: 0,
                    tokens: 28,
                    chars: 30,
                    excerpt: '每晚十点供应星尘麦酒。',
                  ),
                ],
                skippedEntries: [],
                staticCount: 0,
                dynamicCount: 1,
                totalEntries: 1,
                estimatedTokens: 28,
                tokenBudget: 2048,
              );
            },
          ),
          child: const Text('打开'),
        ),
      ),
    ));

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('worldbook_simulator_dialog')), findsOneWidget);

    await tester.tap(find.byKey(const Key('worldbook_sim_run_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('worldbook_sim_summary')), findsOneWidget);
    expect(find.textContaining('银月酒馆'), findsWidgets);
    expect(find.textContaining('28 / 2048 tok'), findsOneWidget);
  });

  testWidgets('ChatInputBar renders metered, low-balance, and free cost estimate pills',
      (tester) async {
    final notifier = ValueNotifier<ChatCostEstimate?>(
      const ChatCostEstimate(
        isMetered: true,
        channelMode: 'official',
        modelDisplayName: 'Flash',
        label: '官方计量',
        estimatedInputTokens: 1800,
        estimatedMaxOutputTokens: 2048,
        minCost: 0.002,
        maxCost: 0.015,
        reserveAmount: 0.015,
        walletBalance: 5.0,
        canAfford: true,
      ),
    );

    await tester.pumpWidget(_wrapApp(
      ChatInputBar(
        isGenerating: false,
        accentColor: const Color(0xFF8B5CF6),
        blur: 0,
        costEstimateListenable: notifier,
        onSend: (_) => true,
        onSendVoice: (_, __) {},
        onStop: () {},
      ),
    ));
    await tester.pump();
    expect(find.byKey(const Key('chat_cost_estimate_pill')), findsOneWidget);
    expect(find.textContaining('约 1.8k tok'), findsOneWidget);

    notifier.value = const ChatCostEstimate(
      isMetered: false,
      channelMode: 'chatgpt_plan',
      modelDisplayName: 'gpt-5',
      label: '订阅直连 · 免费',
      estimatedInputTokens: 640,
      estimatedMaxOutputTokens: 2048,
      minCost: 0,
      maxCost: 0,
      reserveAmount: 0,
      walletBalance: 0,
      canAfford: true,
    );
    await tester.pump();
    expect(find.textContaining('订阅直连 · 免费'), findsOneWidget);
    notifier.dispose();
  });

  testWidgets('MemoryHitsBadge displays count and opens detail dialog on tap',
      (tester) async {
    const hits = [
      MemoryHitItem(
        source: 'semantic',
        role: 'user',
        excerpt: '还记得我们约定在钟楼见面吗？',
        score: 0.82,
      ),
      MemoryHitItem(
        source: 'timeline',
        role: 'assistant',
        excerpt: '我会带着那把铜钥匙准时赴约。',
      ),
    ];

    await tester.pumpWidget(_wrapApp(
      Builder(
        builder: (context) => MemoryHitsBadge(
          hits: hits,
          accentColor: const Color(0xFF8B5CF6),
          onTap: () => showMemoryHitsDialog(
            context,
            hits: hits,
            accentColor: const Color(0xFF8B5CF6),
          ),
        ),
      ),
    ));

    expect(find.text('回忆命中 2 条（语义 1）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('memory_hits_badge')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('memory_hits_dialog')), findsOneWidget);
    expect(find.textContaining('相似度 82%'), findsOneWidget);
    expect(find.textContaining('约定在钟楼见面'), findsOneWidget);
  });
}
