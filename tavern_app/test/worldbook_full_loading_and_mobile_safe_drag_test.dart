import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/floating_plugin_overlay.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view.dart';
import 'package:tavern_app/features/worldbook/domain/worldbook_package.dart';
import 'package:tavern_app/features/worldbook/presentation/worldbook_controller.dart';

const _kPngDataUri =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6pEAAAAASUVORK5CYII=';

class _StubPluginCenterNotifier extends PluginCenterNotifier {
  _StubPluginCenterNotifier(this._seed);
  final PluginCenterState _seed;

  @override
  PluginCenterState build() => _seed;

  @override
  Future<void> syncFromServer() async {}

  @override
  Future<void> syncFromServerSilent() async {}
}

class _StubFloatingPluginNotifier extends FloatingPluginNotifier {
  _StubFloatingPluginNotifier(FloatingPluginState initial) : super() {
    state = initial;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('世界书完整加载默认值与空 key 回退解析回归测试', () {
    test('parseSillyTavernWorldbook 在 key 为空数组时自动回退读取 keys 与 keysecondary', () {
      final raw = jsonEncode({
        'name': '---VTB拍卖',
        'entries': {
          '42': {
            'uid': 42,
            'comment': 'V-明前奶绿',
            'key': <String>[],
            'keys': ['明前奶绿', '奶绿'],
            'secondary_keys': <String>[],
            'keysecondary': ['七星娱乐'],
            'constant': false,
            'content': '30岁花店关门后进入七星娱乐以38号陪侍“明前奶绿”身份工作。',
          },
        },
      });

      final parsed = WorldbookLibraryNotifier.parseSillyTavernWorldbook(raw);
      expect(parsed, isNotNull);
      expect(parsed!.title, '---VTB拍卖');
      expect(parsed.entries.length, 1);
      final entry = parsed.entries.first;
      expect(entry.title, 'V-明前奶绿');
      expect(entry.isConstant, isFalse);
      expect(entry.keywords, '明前奶绿, 奶绿');
      expect(entry.secondaryKeywords, '七星娱乐');
    });

    test('BoundWorldbookItem 与 WorldbookSimulationResult 默认预算提升至 16384', () {
      const bound = BoundWorldbookItem(
        worldbookId: 'wb_vtb',
        title: '---VTB拍卖',
      );
      expect(bound.tokenBudget, 16384);

      final sim = WorldbookSimulationResult.fromJson(const {
        'matchedEntries': [],
        'skippedEntries': [],
        'staticCount': 0,
        'dynamicCount': 0,
        'totalEntries': 0,
        'estimatedTokens': 0,
      });
      expect(sim.tokenBudget, 16384);
    });
  });

  testWidgets('移动端 FloatingPluginOverlay 拖拽避开顶部状态栏与底部导航安全区',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final twintail = TavernPluginModel.fromJson({
      'id': 'plg_twintail',
      'slug': 'twintail',
      'name': '双马尾插件',
      'version': '5.6.24',
      'author': '酒馆助手',
      'sourceType': 'zip',
      'runtimeType': 'hybrid',
      'entryJs': 'index.js',
      'hasSandboxUi': true,
      'supportsRequestOverrides': true,
      'isSettingsBackup': false,
      'sandboxUrl': '/api/plugins/sandbox/plg_twintail/host.html?stoken=t1',
      'isEnabled': true,
      'loadOrder': 50,
      'settings': {},
      'hooks': {},
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginCenterProvider.overrideWith(
            () => _StubPluginCenterNotifier(
              PluginCenterState(activeModel: 'gemini', plugins: [twintail]),
            ),
          ),
          floatingPluginProvider.overrideWith(
            (ref) => _StubFloatingPluginNotifier(
              const FloatingPluginState(
                ballMetaByPluginId: {
                  'plg_twintail': PluginFloatingBallMeta(
                    pluginId: 'plg_twintail',
                    iconUrl: _kPngDataUri,
                    label: '双马尾',
                    hasTrigger: true,
                  ),
                },
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: const MediaQuery(
            data: MediaQueryData(
              size: Size(390, 844),
              padding: EdgeInsets.only(top: 44, bottom: 34),
            ),
            child: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Center(child: Text('移动端聊天页')),
                  FloatingPluginOverlay(
                    characterId: 'char_vtb',
                    topClearance: 68,
                    bottomClearance: 108,
                    rightClearance: 12,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final dockFinder = find.byKey(const Key('floating_plugin_dock_pill'));
    final orbFinder = find.byKey(const Key('floating_plugin_orb_plg_twintail'));
    expect(dockFinder, findsOneWidget);
    expect(orbFinder, findsOneWidget);

    // 猛烈向上拖入系统状态栏区域，必须被安全区拦在 top >= 48px
    await tester.drag(dockFinder, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(tester.getRect(dockFinder).top, greaterThanOrEqualTo(48.0));

    await tester.drag(orbFinder, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(tester.getRect(orbFinder).top, greaterThanOrEqualTo(48.0));

    // 猛烈向下拖入系统底部导航栏区域，必须被安全区拦在 bottom <= 844 - 38
    await tester.drag(dockFinder, const Offset(0, 1200));
    await tester.pumpAndSettle();
    expect(tester.getRect(dockFinder).bottom, lessThanOrEqualTo(844.0 - 38.0 + 0.5));
  });
}
