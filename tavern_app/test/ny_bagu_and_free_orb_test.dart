import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/widgets/message_item.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/floating_plugin_overlay.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view.dart';

// 1x1 valid transparent PNG encoded as base64 data URI
const _kSamplePngDataUri =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6pEAAAAASUVORK5CYII=';

class _SeedPluginCenterNotifier extends PluginCenterNotifier {
  _SeedPluginCenterNotifier(this._seed);

  final PluginCenterState _seed;

  @override
  PluginCenterState build() => _seed;

  @override
  Future<void> syncFromServer() async {}

  @override
  Future<void> syncFromServerSilent() async {}
}

class _SeedFloatingPluginNotifier extends FloatingPluginNotifier {
  _SeedFloatingPluginNotifier(FloatingPluginState initial) : super() {
    state = initial;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('抬升的双马尾悬浮球初始避让右栏，拖拽后可独立全屏自由移动到任意边缘（含右侧栏与左侧立绘区）',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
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
    final nyPlugin = TavernPluginModel.fromJson({
      'id': 'plg_ny',
      'slug': 'ny-bagu',
      'name': 'Ny八股去除器',
      'version': '1.0.5',
      'author': 'Ny',
      'sourceType': 'github',
      'runtimeType': 'hybrid',
      'entryJs': 'index.js',
      'hasSandboxUi': true,
      'supportsRequestOverrides': false,
      'isSettingsBackup': false,
      'sandboxUrl': '/api/plugins/sandbox/plg_ny/host.html?stoken=t2',
      'isEnabled': true,
      'loadOrder': 60,
      'settings': {},
      'hooks': {},
    });

    final seedPlugins = PluginCenterState(
      activeModel: 'gemini-4-hydrogen',
      plugins: [twintail, nyPlugin],
    );
    final seedFloat = FloatingPluginState(
      ballMetaByPluginId: {
        'plg_twintail': const PluginFloatingBallMeta(
          pluginId: 'plg_twintail',
          iconUrl: _kSamplePngDataUri,
          label: '双马尾',
          hasTrigger: true,
        ),
      },
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pluginCenterProvider.overrideWith(
            () => _SeedPluginCenterNotifier(seedPlugins),
          ),
          floatingPluginProvider.overrideWith(
            (ref) => _SeedFloatingPluginNotifier(seedFloat),
          ),
        ],
        child: MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: const Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Center(child: Text('桌面端三栏聊天舞台')),
                FloatingPluginOverlay(
                  characterId: 'char_demo',
                  topClearance: 68,
                  bottomClearance: 108,
                  rightClearance: 332,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final orbFinder = find.byKey(const Key('floating_plugin_orb_plg_twintail'));
    final dockFinder = find.byKey(const Key('floating_plugin_dock_pill'));
    expect(orbFinder, findsOneWidget);
    expect(dockFinder, findsOneWidget);

    // 1. 首次未拖拽出生点严格避让右侧 332px 控制台
    final initOrbRect = tester.getRect(orbFinder);
    final initDockRect = tester.getRect(dockFinder);
    expect(initDockRect.right, lessThanOrEqualTo(1280.0 - 332.0 + 1.0));
    expect(initOrbRect.right, lessThanOrEqualTo(1280.0 - 332.0 + 1.0));

    // 2. 向右拖拽 460px：彻底突破中间列限制，进入右侧控制面板区域；且主胶囊独立不动
    await tester.drag(orbFinder, const Offset(460, 0));
    await tester.pumpAndSettle();
    final rightOrbRect = tester.getRect(orbFinder);
    final dockAfterOrbDrag = tester.getRect(dockFinder);
    expect(rightOrbRect.right, greaterThan(1150.0));
    expect((dockAfterOrbDrag.left - initDockRect.left).abs(), lessThan(1.0));

    // 3. 向左拖拽 1250px：可自由停靠最左侧立绘边缘
    await tester.drag(orbFinder, const Offset(-1250, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(orbFinder).left, lessThanOrEqualTo(16.0));

    // 4. 向上拖拽 760px：可自由停靠顶部栏区域
    await tester.drag(orbFinder, const Offset(0, -760));
    await tester.pumpAndSettle();
    expect(tester.getRect(orbFinder).top, lessThanOrEqualTo(16.0));

    // 5. 向下拖拽 800px：可自由停靠底部输入栏区域
    await tester.drag(orbFinder, const Offset(0, 800));
    await tester.pumpAndSettle();
    expect(tester.getRect(orbFinder).bottom, greaterThanOrEqualTo(790.0));

    // 6. 主悬浮胶囊也支持跨越右栏全屏自由拖拽
    await tester.drag(dockFinder, const Offset(420, -400));
    await tester.pumpAndSettle();
    final movedDock = tester.getRect(dockFinder);
    expect(movedDock.right, greaterThan(1100.0));
    expect(movedDock.top, lessThan(300.0));
  });

  testWidgets('ChatMessageItem 展示 Ny八股去除器独立提示胶囊与修改明细弹窗并支持一键还原原稿',
      (tester) async {
    final cleanReport = PluginCleanReport.fromJson({
      'pluginId': 'plg_ny',
      'pluginName': 'Ny八股去除器',
      'mode': 'silent',
      'keepOriginal': true,
      'restored': false,
      'totalHits': 3,
      'regexHits': 2,
      'syntaxHits': 1,
      'originalText': '她瞳孔地震，倒吸一口凉气。那不是错觉，而是本能。',
      'cleanedText': '她眼神一紧，猛地屏住呼吸。那是本能。',
      'hits': [
        {
          'type': 'regex',
          'ruleId': 'phys_pupil_quake',
          'ruleName': '瞳孔地震',
          'before': '瞳孔地震',
          'after': '眼神一紧',
        },
        {
          'type': 'regex',
          'ruleId': 'phys_gasp',
          'ruleName': '倒吸凉气',
          'before': '倒吸一口凉气',
          'after': '猛地屏住呼吸',
        },
        {
          'type': 'syntax',
          'ruleId': 'negativeParallelism',
          'ruleName': '否定排比去味',
          'before': '那不是错觉，而是本能',
          'after': '那是本能',
        },
      ],
    });

    final msg = ChatMessage(
      id: 'm_ny_1',
      role: MessageRole.assistant,
      branches: const ['她眼神一紧，猛地屏住呼吸。那是本能。'],
      pluginCleanReport: cleanReport,
      createdAt: DateTime(2026, 12, 26, 12, 0),
    );

    final toggledArgs = <bool>[];
    for (final cfg in [
      (const Size(360, 780), ReadingMode.immersive),
      (const Size(1440, 900), ReadingMode.bubble),
    ]) {
      tester.view.physicalSize = cfg.$1;
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChatMessageItem(
                message: msg,
                characterName: '星野奏',
                accentColor: const Color(0xFFFB7299),
                isLatestAssistant: true,
                prefs: UiPreferences(readingMode: cfg.$2),
                onSwipeBranch: (_) {},
                onRegenerate: () {},
                onEdit: (_) {},
                onDelete: () {},
                onToggleCleanDraft: (restore) async {
                  toggledArgs.add(restore);
                  return true;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pill = find.byKey(const Key('message_plugin_clean_pill_m_ny_1'));
      expect(pill, findsOneWidget);
      expect(find.text('已去八股 3 处'), findsOneWidget);

      await tester.tap(pill);
      await tester.pumpAndSettle();

      expect(find.text('Ny八股去除器'), findsOneWidget);
      expect(find.text('共 3 处 | 老套词汇 2 处 | 啰嗦句式 1 处'), findsOneWidget);
      expect(find.text('瞳孔地震'), findsWidgets);
      expect(find.text('眼神一紧'), findsOneWidget);
      expect(find.text('一键恢复原稿'), findsOneWidget);

      await tester.tap(find.byKey(const Key('plugin_clean_toggle_draft_btn')));
      await tester.pumpAndSettle();

      expect(toggledArgs.last, isTrue);
      expect(find.text('一键应用去八股'), findsOneWidget);

      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    }

    // 验证 review 模式待审提示文案
    final reviewMsg = msg.copyWith(
      pluginCleanReport: PluginCleanReport.fromJson({
        'pluginId': 'plg_ny',
        'pluginName': 'Ny八股去除器',
        'mode': 'review',
        'keepOriginal': true,
        'restored': true,
        'totalHits': 2,
        'regexHits': 2,
        'syntaxHits': 0,
        'originalText': '原稿',
        'cleanedText': '净化版',
        'hits': const [],
      }),
    );
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTavernTheme(TavernThemePreset.values.first),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ChatMessageItem(
              message: reviewMsg,
              characterName: '星野奏',
              accentColor: const Color(0xFFFB7299),
              isLatestAssistant: true,
              prefs: const UiPreferences(readingMode: ReadingMode.immersive),
              onSwipeBranch: (_) {},
              onRegenerate: () {},
              onEdit: (_) {},
              onDelete: () {},
              onToggleCleanDraft: (_) async => true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('去八股待审 2 处'), findsOneWidget);

    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
