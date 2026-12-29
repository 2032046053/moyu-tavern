import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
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
}
