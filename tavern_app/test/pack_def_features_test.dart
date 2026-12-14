import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/characters/domain/character_card_exporter.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/chat_screen.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_inspiration_and_lore_sheets.dart';
import 'package:tavern_app/features/settings/presentation/personal_backup_tile.dart';

void main() {
  test('角色卡 V2 导出完整保留 alternate_greetings 多开场白', () {
    const card = CharacterCardModel(
      id: 'char_alt_test',
      name: '星野凌音',
      title: '观星少女',
      tagline: '灯塔守望者',
      tags: ['观星', '多开场白'],
      openingMessage: '主开场白内容',
      alternateGreetings: ['雨夜开场白', '流星雨开场白'],
      themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
      accentColor: Color(0xFFFB7299),
      lorebookCount: 2,
      lastMessagePreview: '预览',
      lastActiveLabel: '自建',
    );

    final v2 = CharacterCardPngExporter.buildCardV2Json(card);
    final data = v2['data'] as Map<String, dynamic>;
    expect(data['alternate_greetings'], ['雨夜开场白', '流星雨开场白']);
  });

  testWidgets('WorldbookHitsBadge 正确展示命中统计并可点开透视弹窗', (tester) async {
    final hits = [
      WorldbookHitItem.fromJson(const {
        'title': '灯塔常驻规矩',
        'bookTitle': '星海设定集',
        'zone': 'static',
        'matchedKeyword': '常驻加载',
        'tokens': 42,
        'excerpt': '顶层星象仪午夜自动转动。',
      }),
      WorldbookHitItem.fromJson(const {
        'title': '暗影怀表秘密',
        'bookTitle': '星海设定集',
        'zone': 'dynamic',
        'matchedKeyword': '怀表',
        'tokens': 58,
        'excerpt': '银色怀表刻着旧纪元日期。',
      }),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.values.first),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: WorldbookHitsBadge(
                hits: hits,
                accentColor: const Color(0xFFFB7299),
                onTap: () => showWorldbookHitsDialog(
                  ctx,
                  hits: hits,
                  accentColor: const Color(0xFFFB7299),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('命中 2 条设定（动态 1）'), findsOneWidget);
    await tester.tap(find.byType(WorldbookHitsBadge));
    await tester.pumpAndSettle();

    expect(find.textContaining('本轮世界书命中透视'), findsOneWidget);
    expect(find.textContaining('命中关键词：「怀表」'), findsOneWidget);
    expect(find.textContaining('灯塔常驻规矩'), findsOneWidget);
  });

  testWidgets('卡文灵感助手正确展示 3 条风格回复并支持一键填入', (tester) async {
    String filled = '';

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.values.first),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showReplySuggestionsDialog(
                ctx,
                characterName: '星野凌音',
                accentColor: const Color(0xFFFB7299),
                onFetchSuggestions: () async => const [
                  ReplySuggestionItem(style: '温柔互动', text: '温柔回复测试'),
                  ReplySuggestionItem(style: '推进剧情', text: '推进回复测试'),
                  ReplySuggestionItem(style: '整活反差', text: '整活回复测试'),
                ],
                onFillInput: (v) => filled = v,
                onSendDirectly: (_) {},
              ),
              child: const Text('打开灵感'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开灵感'));
    await tester.pumpAndSettle();

    expect(find.text('温柔互动'), findsOneWidget);
    expect(find.text('推进剧情'), findsOneWidget);
    expect(find.text('整活反差'), findsOneWidget);

    await tester.tap(find.text('填入输入框').first);
    await tester.pumpAndSettle();
    expect(filled, '温柔回复测试');
  });

  testWidgets('PersonalBackupTile 正常渲染整号导出与导入按钮', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: PersonalBackupTile(),
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('settings_personal_backup_export_btn')), findsOneWidget);
    expect(find.byKey(const Key('settings_personal_backup_import_btn')), findsOneWidget);
  });

  testWidgets('桌面聊天室最近旅伴速切条默认隐藏，点击顶栏开关展开常驻，点收起恢复隐藏', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final firstChar = container.read(characterListProvider).first;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: ChatScreen(characterId: firstChar.id),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 默认隐藏
    expect(find.byKey(const Key('desktop_recent_companions_strip')), findsNothing);
    expect(find.byKey(const Key('desktop_recent_companions_toggle_btn')), findsOneWidget);

    // 点开顶栏开关后展开常驻
    await tester.tap(find.byKey(const Key('desktop_recent_companions_toggle_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const Key('desktop_recent_companions_strip')), findsOneWidget);

    // 点击速切条右侧收起按钮恢复隐藏
    await tester.tap(find.byKey(const Key('desktop_recent_companions_collapse_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const Key('desktop_recent_companions_strip')), findsNothing);
  });
}
