import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/worldbook/domain/worldbook_package.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_controller.dart';
import 'package:tavern_app/features/worldbook/presentation/widgets/worldbook_diagnostics_dialog.dart';
import 'package:tavern_app/features/worldbook/presentation/widgets/worldbook_editor_dialog.dart';

Widget _wrapWithProviders(Widget child, {Size surfaceSize = const Size(1280, 820)}) {
  return ProviderScope(
    child: MaterialApp(
      theme: buildTavernTheme(TavernThemePreset.values.first),
      home: MediaQuery(
        data: MediaQueryData(size: surfaceSize),
        child: Scaffold(body: child),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'WorldbookEditorDialog edits entries, toggles flags, adds entry, and saves cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const privateBook = WorldbookPackageModel(
        id: 'wb_local_edit_1',
        title: '个人测试世界书',
        author: '旅人',
        summary: '用于编辑测试',
        coverAsset: '',
        accentColor: Color(0xFF8B5CF6),
        tags: ['测试'],
        downloadsCount: 1,
        isOfficial: false,
        isPrivate: true,
        canEdit: true,
        entries: [
          WorldbookEntryModel(
            id: 'e1',
            title: '旧词条',
            keywords: '旧词',
            content: '旧的世界观设定正文。',
          ),
        ],
      );

      WorldbookPackageModel? savedResult;

      await tester.pumpWidget(
        _wrapWithProviders(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                savedResult = await showWorldbookEditorDialog(
                  context,
                  book: privateBook,
                  userId: 'u_test',
                );
              },
              child: const Text('打开编辑器'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开编辑器'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('worldbook_editor_dialog')), findsOneWidget);
      expect(find.byKey(const Key('worldbook_editor_readonly_banner')), findsNothing);

      // 展开书卷信息修改标题
      await tester.tap(find.byKey(const Key('worldbook_editor_toggle_meta_btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('worldbook_editor_title_input')),
        '个人测试世界书 · 已修订',
      );
      await tester.pump();

      // 新增一条带 ignoreBudget 标志的词条
      await tester.tap(find.byKey(const Key('worldbook_editor_add_entry_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('worldbook_entry_edit_dialog')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('worldbook_entry_title_input')),
        '明前奶绿档案',
      );
      await tester.enterText(
        find.byKey(const Key('worldbook_entry_keywords_input')),
        '明前奶绿, 奶绿',
      );
      await tester.enterText(
        find.byKey(const Key('worldbook_entry_content_input')),
        '30岁花店关门后进入七星娱乐担任38号陪侍。',
      );

      // 展开高级标志并勾选 ignoreBudget
      await tester.ensureVisible(
        find.byKey(const Key('worldbook_entry_advanced_tile')),
      );
      await tester.tap(find.byKey(const Key('worldbook_entry_advanced_tile')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('worldbook_entry_ignore_budget_switch')),
      );
      await tester.tap(
        find.byKey(const Key('worldbook_entry_ignore_budget_switch')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('worldbook_entry_apply_btn')));
      await tester.pumpAndSettle();
      expect(find.text('明前奶绿档案'), findsOneWidget);
      expect(find.text('无视限额'), findsOneWidget);

      // 保存修改
      await tester.tap(find.byKey(const Key('worldbook_editor_save_btn')));
      await tester.pumpAndSettle();

      expect(savedResult, isNotNull);
      expect(savedResult!.title, '个人测试世界书 · 已修订');
      expect(savedResult!.entries.length, 2);
      expect(savedResult!.entries.first.title, '明前奶绿档案');
      expect(savedResult!.entries.first.ignoreBudget, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WorldbookEditorDialog shows fork banner for read-only public book and forks into editable copy (mobile 360px)',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const publicBook = WorldbookPackageModel(
        id: 'wb_public_ro',
        title: '官方公共书',
        author: '墨屿馆长',
        summary: '公共世界书不可直接覆盖',
        coverAsset: '',
        accentColor: Color(0xFFFB7299),
        tags: ['官方'],
        downloadsCount: 99,
        isOfficial: true,
        isPrivate: false,
        canEdit: false,
        entries: [
          WorldbookEntryModel(
            id: 'e_pub',
            title: '公共词条',
            keywords: '星海',
            content: '公共世界观设定。',
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapWithProviders(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showWorldbookEditorDialog(
                context,
                book: publicBook,
                userId: 'u_test',
              ),
              child: const Text('打开只读'),
            ),
          ),
          surfaceSize: const Size(360, 740),
        ),
      );

      await tester.tap(find.text('打开只读'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('worldbook_editor_readonly_banner')), findsOneWidget);
      expect(find.byKey(const Key('worldbook_editor_fork_btn')), findsOneWidget);

      // 一键克隆为个人可编辑副本
      await tester.tap(find.byKey(const Key('worldbook_editor_fork_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('worldbook_editor_readonly_banner')), findsNothing);
      expect(find.byKey(const Key('worldbook_editor_save_btn')), findsOneWidget);
      expect(find.textContaining('个人编辑版'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WorldbookDiagnosticsDialog displays health issues, jumps to edit, and runs trigger simulation (mobile 360px)',
    (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const badBook = WorldbookPackageModel(
        id: 'wb_diag_test',
        title: '体检测试世界书',
        author: '旅人',
        summary: '含缺关键词与正常词条',
        coverAsset: '',
        accentColor: Color(0xFF2EA8FF),
        tags: ['体检'],
        downloadsCount: 1,
        isPrivate: true,
        canEdit: true,
        entries: [
          WorldbookEntryModel(
            id: 'e_bad_nokey',
            title: '缺少关键词词条',
            keywords: '',
            content: '这条动态词条没有写关键词。',
            isConstant: false,
          ),
          WorldbookEntryModel(
            id: 'e_good',
            title: '银月酒馆',
            keywords: '银月, 酒馆',
            content: '银月酒馆每晚供应星尘麦酒。',
            isConstant: false,
          ),
        ],
      );

      String? jumpedEntryId;

      await tester.pumpWidget(
        _wrapWithProviders(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showWorldbookDiagnosticsDialog(
                context,
                book: badBook,
                onEditEntry: (id) => jumpedEntryId = id,
                onDiagnoseOverride: ({
                  required scanText,
                  required bookLoadMode,
                  required tokenBudget,
                  required scanDepth,
                  required recursive,
                  required maxRecursionDepth,
                }) async {
                  return WorldbookLibraryNotifier.buildLocalDiagnosticReport(
                    bookId: badBook.id,
                    title: badBook.title,
                    entries: badBook.entries,
                    bookLoadMode: bookLoadMode,
                    tokenBudget: tokenBudget,
                    scanDepth: scanDepth,
                    recursive: recursive,
                  );
                },
              ),
              child: const Text('打开体检'),
            ),
          ),
          surfaceSize: const Size(360, 760),
        ),
      );

      await tester.tap(find.text('打开体检'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('worldbook_diagnostics_dialog')), findsOneWidget);
      expect(find.byKey(const Key('worldbook_diag_score_card')), findsOneWidget);
      expect(find.textContaining('缺少有效关键词'), findsOneWidget);

      // 切换至「关键词触发模拟」Tab 并运行模拟
      await tester.tap(find.byKey(const Key('worldbook_diag_tab_sim')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('worldbook_diag_sim_input')),
        '今晚一起去银月酒馆喝一杯吧',
      );
      await tester.tap(find.byKey(const Key('worldbook_diag_sim_run_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('worldbook_diag_sim_summary')), findsOneWidget);
      expect(find.textContaining('银月酒馆'), findsWidgets);

      // 切回体检 Tab 并点击「去编辑」跳转指定问题词条
      await tester.tap(find.byKey(const Key('worldbook_diag_tab_health')));
      await tester.pumpAndSettle();
      final fixFinder = find.byKey(const Key('worldbook_diag_fix_e_bad_nokey'));
      await Scrollable.ensureVisible(
        tester.element(fixFinder),
        alignment: 0.4,
      );
      await tester.pumpAndSettle();
      await tester.tap(fixFinder);
      await tester.pumpAndSettle();

      expect(jumpedEntryId, 'e_bad_nokey');
      expect(tester.takeException(), isNull);
    },
  );
}
