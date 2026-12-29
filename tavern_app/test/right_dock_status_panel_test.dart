import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/presentation/widgets/card_status_hud_sheet.dart';
import 'package:tavern_app/features/chat/presentation/widgets/right_dock_status_panel.dart';
import 'package:tavern_app/features/chat/presentation/widgets/session_control_drawer.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';

class _FakePluginNotifier extends PluginCenterNotifier {
  _FakePluginNotifier(this._seed);

  final PluginCenterState _seed;

  @override
  PluginCenterState build() => _seed;

  @override
  Future<void> syncFromServer() async {}
}

CharacterCardModel _sampleCharacter() {
  return const CharacterCardModel(
    id: 'char_luoling',
    name: '洛泠',
    title: '深海观察者',
    tagline: '沉默而敏锐的同行者',
    tags: <String>['测试'],
    openingMessage: '……你来了。',
    themeColors: <Color>[Color(0xFF1F163D), Color(0xFF12182D)],
    accentColor: Color(0xFFFB7299),
    lorebookCount: 2,
    lastMessagePreview: '……你来了。',
    lastActiveLabel: '刚刚',
    systemPersona: '测试角色',
  );
}

TavernPluginModel _fakeSandboxPlugin({
  required String id,
  required String slug,
  required String name,
  int loadOrder = 100,
}) {
  return TavernPluginModel.fromJson({
    'id': id,
    'slug': slug,
    'name': name,
    'version': '0.5.0',
    'author': 'Tester',
    'description': '$name 面板',
    'runtimeType': 'sillytavern_js',
    'hasSandboxUi': true,
    'sandboxUrl': '/api/plugins/sandbox/$id/host.html?stoken=fake',
    'isEnabled': true,
    'loadOrder': loadOrder,
  });
}

CardStatusBundle _sampleCardStatusBundle() {
  return const CardStatusBundle(
    chatId: 'chat_1',
    characterId: 'char_luoling',
    characterName: '洛泠',
    hasCardHud: true,
    hasHtmlWidget: true,
    latestHtmlTitle: '洛泠实时面板',
    sandboxBaseUrl: '/api/chats/chat_1/card-sandbox/host.html?stoken=fake',
    hasMvu: true,
    statData: <String, dynamic>{
      '开发度': <String, dynamic>{
        '综合阶段': 'Lv.1 初醒生涩',
        '当前进度': '60%',
      },
      '持有物品': <String>['黑曜石挂坠', '记录本'],
    },
    lastDiff: <CardMvuDiffItem>[
      CardMvuDiffItem(
        path: '开发度.当前进度',
        label: '当前进度',
        op: 'replace',
        summary: '45% -> 60%',
        before: '45%',
        after: '60%',
      ),
    ],
    scripts: <CardScriptSummaryItem>[
      CardScriptSummaryItem(
        id: 'scr_status',
        name: '卡内状态脚本',
        enabled: true,
        buttons: <String>['状态栏'],
      ),
    ],
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('右侧边栏工具箱与状态栏切换测试', () {
    test('状态栏源收集会自动优先排列角色卡前端、状态栏插件与 MVU 变量', () {
      final plugins = <TavernPluginModel>[
        _fakeSandboxPlugin(
          id: 'plg_nde',
          slug: 'nde-director',
          name: 'NDE 故事生态',
          loadOrder: 10,
        ),
        _fakeSandboxPlugin(
          id: 'plg_aph',
          slug: 'aphrodite-status',
          name: 'Aphrodite 角色监控·状态栏',
          loadOrder: 90,
        ),
      ];
      final sources = collectRightDockStatusSources(
        plugins,
        _sampleCardStatusBundle(),
      );

      expect(sources.map((s) => s.id).toList(), <String>[
        'card_widget',
        'card_script:scr_status',
        'plugin:plg_aph',
        'plugin:plg_nde',
        'card_mvu',
      ]);
    });

    testWidgets('无状态栏插件且无角色卡状态栏时不显示切换条，保持原工具箱零变化', (tester) async {
      await tester.binding.setSurfaceSize(const Size(306, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pluginCenterProvider.overrideWith(
              () => _FakePluginNotifier(const PluginCenterState()),
            ),
          ],
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: SessionControlDrawer(
                character: _sampleCharacter(),
                embedded: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('right_dock_mode_switcher')), findsNothing);
      expect(find.text('洛泠'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('安装状态栏插件或角色卡状态栏后支持右侧无缝切换工具箱/状态栏与多源切换且多视口零溢出',
        (tester) async {
      final plugins = <TavernPluginModel>[
        _fakeSandboxPlugin(
          id: 'plg_aph',
          slug: 'aphrodite-status',
          name: 'Aphrodite 状态栏',
        ),
        _fakeSandboxPlugin(
          id: 'plg_nde',
          slug: 'nde-director',
          name: 'NDE 导演',
        ),
      ];

      for (final viewport in const <Size>[
        Size(306, 800),
        Size(372, 820),
        Size(360, 780),
        Size(1440, 900),
      ]) {
        await tester.binding.setSurfaceSize(viewport);

        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('scope_${viewport.width}_${viewport.height}'),
            overrides: [
              pluginCenterProvider.overrideWith(
                () => _FakePluginNotifier(
                  PluginCenterState(plugins: plugins),
                ),
              ),
            ],
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: viewport.width > 420 ? 372 : viewport.width,
                    height: viewport.height,
                    child: SessionControlDrawer(
                      character: _sampleCharacter(),
                      embedded: true,
                      cardStatusBundle: _sampleCardStatusBundle(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 默认展示切换条且落在「工具箱」
        expect(find.byKey(const Key('right_dock_mode_switcher')), findsOneWidget);
        expect(find.byKey(const Key('right_dock_tab_tools')), findsOneWidget);
        expect(find.byKey(const Key('right_dock_tab_status')), findsOneWidget);
        expect(find.text('开启新聊天'), findsOneWidget);

        // 切到「状态栏」
        await tester.tap(find.byKey(const Key('right_dock_tab_status')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('right_dock_status_panel')), findsOneWidget);
        expect(
          find.byKey(const Key('right_dock_sandbox_preview_card_widget')),
          findsOneWidget,
        );

        // 切到 Aphrodite 插件状态栏源
        final aphChip = find.byKey(const Key('right_dock_source_plugin:plg_aph'));
        await tester.ensureVisible(aphChip);
        await tester.tap(aphChip);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('right_dock_sandbox_preview_plugin:plg_aph')),
          findsOneWidget,
        );

        // 切到角色 MVU 数值变量源并核验渲染内容
        final mvuChip = find.byKey(const Key('right_dock_source_card_mvu'));
        await tester.ensureVisible(mvuChip);
        await tester.tap(mvuChip);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('right_dock_mvu_list')), findsOneWidget);
        expect(find.text('本轮数值变动'), findsOneWidget);
        expect(find.text('Lv.1 初醒生涩'), findsOneWidget);

        // 切回「工具箱」
        await tester.tap(find.byKey(const Key('right_dock_tab_tools')));
        await tester.pumpAndSettle();
        expect(find.text('开启新聊天'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.binding.setSurfaceSize(null);
    });
  });
}
