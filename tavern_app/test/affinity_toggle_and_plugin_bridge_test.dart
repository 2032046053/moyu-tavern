import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/widgets/session_control_drawer.dart';
import 'package:tavern_app/features/chat/presentation/widgets/status_bar_card.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_center_screen.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/floating_plugin_overlay.dart';

class _LibraryFakePluginNotifier extends PluginCenterNotifier {
  _LibraryFakePluginNotifier(this._seed);

  final PluginCenterState _seed;
  final List<String> installedLibraryIds = <String>[];

  @override
  PluginCenterState build() => _seed;

  @override
  Future<void> syncFromServer() async {}

  @override
  Future<({TavernPluginModel plugin, bool alreadyInstalled})> installFromLibrary(
    String packageId,
  ) async {
    installedLibraryIds.add(packageId);
    final item = state.library.firstWhere((e) => e.id == packageId);
    final fakeInstalled = TavernPluginModel.fromJson({
      'id': 'plg_installed_$packageId',
      'slug': item.slug,
      'name': item.name,
      'version': item.version,
      'author': item.author,
      'description': item.description,
      'runtimeType': item.runtimeKind,
      'hasSandboxUi': item.hasSandboxUi,
      'isEnabled': true,
      'loadOrder': 100,
    });
    return (plugin: fakeInstalled, alreadyInstalled: false);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('侧边栏好感度总开关与深度插件运行时桥接测试', () {
    testWidgets('StatusBarCard 关闭 showAffinity 时隐藏好感胶囊与进度条并保留地点心境',
        (tester) async {
      const sampleStatus = CharacterStatusData(
        timeText: '22:30 · 雨夜',
        location: '地下拍卖场',
        mood: '冷静审视',
        affinity: 68,
        innerThought: '“先观察全场动向。”',
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: Column(
                children: [
                  StatusBarCard(
                    key: Key('sb_on'),
                    status: sampleStatus,
                    accentColor: Color(0xFFFB7299),
                    blur: 10,
                    showAffinity: true,
                  ),
                  StatusBarCard(
                    key: Key('sb_off'),
                    status: sampleStatus,
                    accentColor: Color(0xFFFB7299),
                    blur: 10,
                    showAffinity: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 开启态显示好感胶囊，关闭态不显示
      expect(
        find.descendant(
          of: find.byKey(const Key('sb_on')),
          matching: find.byKey(const Key('status_bar_affinity_pill')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('sb_off')),
          matching: find.byKey(const Key('status_bar_affinity_pill')),
        ),
        findsNothing,
      );

      // 展开关闭态卡片：保留心境与内心独白，隐藏好感度进度条
      await tester.tap(find.byKey(const Key('sb_off')));
      await tester.pumpAndSettle();
      expect(find.text('当前心境：冷静审视'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const Key('sb_off')),
          matching: find.byKey(const Key('status_bar_affinity_bar')),
        ),
        findsNothing,
      );
    });

    testWidgets('SessionControlDrawer 在 306px 右栏宽度零溢出并可启用/停用角色好感度系统',
        (tester) async {
      const testChar = CharacterCardModel(
        id: 'char_vtb_auction',
        name: 'VTB拍卖会',
        title: '世界观模拟器',
        tagline: '纯剧情模拟',
        tags: ['模拟器'],
        themeColors: [Color(0xFF1F163D), Color(0xFF12182D)],
        accentColor: Color(0xFFFB7299),
        systemPersona: '你负责主持拍卖会。',
        openingMessage: '拍卖会正式开始。',
        lastActiveLabel: '刚刚',
        lastMessagePreview: '拍卖会正式开始。',
        lorebookCount: 2,
        initialLocation: '拍卖大厅',
        initialAffinity: 60,
      );

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: SizedBox(
                width: 306,
                height: 760,
                child: Consumer(
                  builder: (context, ref, _) {
                    capturedRef = ref;
                    return const SessionControlDrawer(
                      character: testChar,
                      embedded: true,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final switchFinder = find.byKey(const Key('drawer_enable_affinity_switch'));
      await tester.scrollUntilVisible(
        switchFinder,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(switchFinder, findsOneWidget);
      expect(
        capturedRef.read(chatSessionProvider(testChar.id)).enableAffinity,
        isTrue,
      );

      await tester.tap(switchFinder);
      await tester.pumpAndSettle();

      expect(
        capturedRef.read(chatSessionProvider(testChar.id)).enableAffinity,
        isFalse,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('moyu_enable_affinity_${testChar.id}'), isFalse);
      expect(tester.takeException(), isNull);
    });

    test('PluginRequestOverrides 深度字段（sessionIdMode/assistantPrefill/antiTruncation/extraBody）往返无损',
        () {
      final ov = PluginRequestOverrides.fromJson({
        'respectTavernSettings': false,
        'thinkingMode': 'control',
        'reasoningEffort': 'high',
        'stream': true,
        'sessionIdMode': 'fixed',
        'assistantPrefill': '*夜风轻拂*',
        'antiTruncation': true,
        'extraBody': {'seed': 123, 'repetition_penalty': 1.05},
      });
      expect(ov.hasActiveOverrides, isTrue);
      expect(ov.sessionIdMode, 'fixed');
      expect(ov.assistantPrefill, '*夜风轻拂*');
      expect(ov.antiTruncation, isTrue);
      expect(ov.extraBody['seed'], 123);

      final rt = PluginRequestOverrides.fromJson(ov.toJson());
      expect(rt.sessionIdMode, 'fixed');
      expect(rt.assistantPrefill, '*夜风轻拂*');
      expect(rt.antiTruncation, isTrue);
      expect(rt.extraBody['repetition_penalty'], 1.05);
    });

    test('dispatchPluginSandboxSlashCommand 精准分发沙盒斜杠指令至聊天室动作', () {
      final events = <String>[];
      void run(String cmd, {bool generating = false}) {
        dispatchPluginSandboxSlashCommand(
          cmd,
          isGenerating: generating,
          onSend: (t) async {
            events.add('send:$t');
            return true;
          },
          onSetInput: (t) => events.add('input:$t'),
          onEcho: (t) => events.add('echo:$t'),
          onContinue: () => events.add('continue'),
          onStartNewChat: () => events.add('new'),
          onRegenerate: () => events.add('regen'),
        );
      }

      run('/send 你好世界');
      run('/send 排队文本', generating: true);
      run('/setinput 草稿内容');
      run('/echo 插件提示成功');
      run('/continue');
      run('/new');
      run('/trigger');
      run('/custom-cmd arg1');

      expect(events, [
        'send:你好世界',
        'input:排队文本',
        'input:草稿内容',
        'echo:插件提示成功',
        'continue',
        'new',
        'regen',
        'input:/custom-cmd arg1',
      ]);
    });

    testWidgets('PluginCenterScreen 以共享去重「插件库」替换官方模板，支持搜索筛选与一键安装零溢出',
        (tester) async {
      final fakeNotifier = _LibraryFakePluginNotifier(
        const PluginCenterState(
          activeModel: 'gemini-4-hydrogen',
          library: [
            SharedPluginLibraryItem(
              id: 'splg_twintail',
              contentHash: 'hash_twintail_1',
              slug: 'twintail-v5',
              name: '双马尾插件 v5.5.22',
              version: '5.5.22',
              author: '社区作者',
              description: '流式抗截断与原生思考档位控制脚本',
              runtimeKind: 'sillytavern_js',
              hasSandboxUi: true,
              uploaderName: '墨屿旅伴',
              installsCount: 28,
              tags: ['酒馆助手脚本', '快捷按钮'],
              installed: false,
              canDelete: true,
            ),
            SharedPluginLibraryItem(
              id: 'splg_regex',
              contentHash: 'hash_regex_2',
              slug: 'clean-typography',
              name: '正文排版正则包',
              version: '1.1.0',
              author: '排版达人',
              description: '自动净化多余空行与残留注释',
              runtimeKind: 'declarative',
              hasSandboxUi: false,
              uploaderName: '书馆管理员',
              installsCount: 12,
              tags: ['规则插件', '正则 3 条'],
              installed: true,
              canDelete: false,
            ),
          ],
        ),
      );

      for (final size in const [Size(360, 780), Size(1280, 860)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pluginCenterProvider.overrideWith(() => fakeNotifier),
            ],
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.starlightOracle),
              home: PluginCenterScreen(key: ValueKey('pc_${size.width}')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('插件库 (2)'), findsOneWidget);
        expect(find.textContaining('官方模板'), findsNothing);

        // 切到「插件库」页签
        await tester.tap(find.text('插件库 (2)'));
        await tester.pumpAndSettle();

        final libraryScrollable = find
            .descendant(
              of: find.byKey(const Key('plugin_library_list')),
              matching: find.byType(Scrollable),
            )
            .first;
        expect(find.text('双马尾插件 v5.5.22'), findsOneWidget);
        expect(find.text('28 次安装'), findsOneWidget);
        expect(find.text('分享者：墨屿旅伴'), findsOneWidget);
        expect(find.byKey(const Key('delete_lib_splg_twintail')), findsOneWidget);
        expect(find.byKey(const Key('delete_lib_splg_regex')), findsNothing);
        await tester.scrollUntilVisible(
          find.text('正文排版正则包'),
          200,
          scrollable: libraryScrollable,
        );
        expect(find.text('正文排版正则包'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 搜索过滤验证（滚回顶部输入关键词）
        await tester.scrollUntilVisible(
          find.byKey(const Key('plugin_library_search_input')),
          -200,
          scrollable: libraryScrollable,
        );
        await tester.enterText(
          find.byKey(const Key('plugin_library_search_input')),
          '双马尾',
        );
        await tester.pumpAndSettle();
        expect(find.text('双马尾插件 v5.5.22'), findsOneWidget);
        expect(find.text('正文排版正则包'), findsNothing);

        // 一键安装验证
        await tester.scrollUntilVisible(
          find.byKey(const Key('install_lib_splg_twintail')),
          120,
          scrollable: libraryScrollable,
        );
        await tester.tap(find.byKey(const Key('install_lib_splg_twintail')));
        await tester.pumpAndSettle();
        expect(fakeNotifier.installedLibraryIds, contains('splg_twintail'));
        expect(tester.takeException(), isNull);
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });
}
