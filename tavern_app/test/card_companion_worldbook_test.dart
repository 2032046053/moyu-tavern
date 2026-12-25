import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/network/tavern_api_client.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/presentation/create_tavern_screen.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_controller.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_library_view.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('角色卡配套世界书前端解析与展示回归测试', () {
    test('tryParseCharacterCardJson 完整保留 data.character_book、顶层 character_book 与多开场白', () {
      final v2Json = jsonEncode({
        'spec': 'chara_card_v2',
        'spec_version': '2.0',
        'data': {
          'name': '莉莉丝',
          'creator_notes': '银月塔炼金术师',
          'description': '掌管禁忌典籍的炼金术师。',
          'first_mes': '「欢迎来到银月塔。」',
          'alternate_greetings': ['「午夜的塔顶风很大。」'],
          'tags': ['奇幻', '炼金'],
          'character_book': {
            'name': '星月秘典',
            'description': '银月塔设定集',
            'entries': [
              {
                'id': 1,
                'comment': '银月法则',
                'keys': [],
                'constant': true,
                'content': '塔内禁止携带未封印结晶。',
              },
              {
                'id': 2,
                'comment': '炼金阵',
                'keys': ['炼金阵', '贤者之石'],
                'secondary_keys': ['血月', '午夜'],
                'constant': false,
                'extensions': {'selectiveLogic': 2},
                'content': '血月之下开启炼金阵。',
              },
            ],
          },
        },
      });

      final parsed = CharacterListNotifier.tryParseCharacterCardJson(v2Json);
      expect(parsed, isNotNull);
      expect(parsed!.name, '莉莉丝');
      expect(parsed.alternateGreetings, ['「午夜的塔顶风很大。」']);
      expect(parsed.embeddedLorebookTitle, '星月秘典');
      expect(parsed.embeddedLorebookSummary, '银月塔设定集');
      expect(parsed.embeddedLorebook.length, 2);
      expect(parsed.embeddedLorebook[0].isConstant, isTrue);
      expect(parsed.embeddedLorebook[1].secondaryKeywords, '血月, 午夜');
      expect(parsed.embeddedLorebook[1].selectiveLogic, 2);

      // 顶层 character_book（entries 为 Map）同样可解析
      final topLevelBookJson = jsonEncode({
        'spec': 'chara_card_v2',
        'data': {
          'name': '墨璃',
          'first_mes': '「请进。」',
        },
        'character_book': {
          'name': '旧书阁目录',
          'entries': {
            '0': {
              'uid': 0,
              'comment': '禁书区',
              'key': ['禁书'],
              'disable': true,
              'content': '三楼东侧为禁书区。',
            },
          },
        },
      });
      final parsedTop =
          CharacterListNotifier.tryParseCharacterCardJson(topLevelBookJson);
      expect(parsedTop, isNotNull);
      expect(parsedTop!.embeddedLorebookTitle, '旧书阁目录');
      expect(parsedTop.embeddedLorebook.length, 1);
      expect(parsedTop.embeddedLorebook.first.enabled, isFalse);
    });

    testWidgets('WorldbookLibraryView 切换到「账号已领」时正确展示角色卡配套私有世界书', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(worldbookLibraryProvider.notifier).upsertServerWorldbook({
        'id': 'wb_companion_999',
        'title': '星月秘典',
        'author': '旅人',
        'summary': '随角色卡「莉莉丝」自动导入的配套世界书',
        'coverUrl': '/uploads/card_test_cover.png',
        'accentHex': '#FB7299',
        'tags': ['角色卡配套', '个人导入'],
        'entries': [
          {
            'id': 'e1',
            'title': '银月法则',
            'keywords': '常驻设定',
            'content': '塔内禁止喧哗。',
            'isConstant': true,
            'enabled': true,
          },
        ],
        'entriesLoaded': true,
        'entriesCount': 1,
        'constantCount': 1,
        'selectiveCount': 0,
        'downloadsCount': 1,
        'isDownloaded': true,
        'isPublished': false,
        'isPrivate': true,
        'targetGender': 'male',
      });

      final ownedBooks =
          container.read(worldbookLibraryProvider).booksForUser('u_guest');
      expect(ownedBooks.any((b) => b.id == 'wb_companion_999'), isTrue);
      final inserted =
          ownedBooks.firstWhere((b) => b.id == 'wb_companion_999');
      expect(
        inserted.coverAsset,
        '${TavernApiClient.instance.baseUrl}/uploads/card_test_cover.png',
      );

      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.values.first),
            home: const Scaffold(body: WorldbookLibraryView()),
          ),
        ),
      );
      await tester.pump();

      // 点击「账号已领 (1)」筛选，私有配套世界书应立即显现而非空白
      await tester.tap(find.textContaining('账号已领'));
      await tester.pumpAndSettle();

      expect(find.text('星月秘典'), findsOneWidget);
    });

    testWidgets('CreateTavernScreen 手动粘贴含 character_book 的 JSON 后展示配套世界书提示条',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.values.first),
            home: const CreateTavernScreen(autoOpenJsonImport: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sampleCard = jsonEncode({
        'spec': 'chara_card_v2',
        'data': {
          'name': '霜华',
          'description': '霜叶亭剑客。',
          'first_mes': '「来者何人？」',
          'character_book': {
            'name': '霜叶剑谱',
            'entries': [
              {
                'comment': '寒霜三式',
                'keys': ['剑法'],
                'content': '见雪封喉。',
              },
            ],
          },
        },
      });

      final jsonField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.hintText?.contains('Character Card V2') ?? false),
      );
      expect(jsonField, findsOneWidget);
      await tester.enterText(jsonField, sampleCard);
      await tester.tap(find.text('解析 JSON 填入表单'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('pending_companion_worldbook_banner')),
        findsOneWidget,
      );
      expect(find.textContaining('霜叶剑谱'), findsWidgets);
    });
  });
}
