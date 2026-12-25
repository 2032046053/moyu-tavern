import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_center_screen.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_detail_sheet.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/floating_plugin_overlay.dart';

class _FakePluginCenterNotifier extends PluginCenterNotifier {
  _FakePluginCenterNotifier(this._seed);

  final PluginCenterState _seed;

  @override
  PluginCenterState build() => _seed;

  @override
  Future<void> syncFromServer() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('第三方插件与 SillyTavern 扩展兼容中心测试', () {
    test('TavernPluginModel 与 PluginHooksConfig JSON 往返解析完整无损', () {
      final sample = TavernPluginModel.fromJson({
        'id': 'plg_1',
        'slug': 'thinking-effort-studio',
        'name': '原生思考与流式档位控制',
        'version': '1.2.0',
        'author': '墨屿官方',
        'description': '原生思考档位与流式切换',
        'homePage': '',
        'sourceType': 'builtin_template',
        'sourceUrl': 'thinking-effort-studio',
        'runtimeType': 'declarative',
        'entryJs': '',
        'entryCss': '',
        'hasSandboxUi': false,
        'sandboxUrl': '',
        'isEnabled': true,
        'loadOrder': 50,
        'settings': {'activeSlot': 'slot_stream_med'},
        'hooks': {
          'promptInjections': [
            {
              'id': 'inj_1',
              'name': '氛围指令',
              'position': 'system_suffix',
              'role': 'system',
              'depth': 1,
              'content': '保持细腻文风',
              'enabled': true,
            },
          ],
          'regexRules': [
            {
              'id': 'rx_1',
              'scriptName': '收敛空行',
              'findRegex': '/\\n{3,}/g',
              'replaceString': '\n\n',
              'placement': [2],
              'disabled': false,
            },
          ],
          'requestOverrides': {
            'thinkingMode': 'control',
            'reasoningEffort': 'medium',
            'stream': false,
          },
          'macros': {'mood': '温柔'},
          'slashCommands': [
            {
              'name': '/effort-high',
              'description': '高思考档位提示',
              'template': '((OOC: 深度推理))',
            },
          ],
        },
        'logs': [
          {
            'ts': '2026-12-25T19:00:00Z',
            'level': 'info',
            'stage': 'prompt',
            'message': '规则已生效',
          },
        ],
      });

      expect(sample.runtimeLabel, '原生规则引擎');
      expect(sample.hooks.requestOverrides.thinkingMode, 'control');
      expect(sample.hooks.requestOverrides.reasoningEffort, 'medium');
      expect(sample.hooks.requestOverrides.stream, isFalse);
      expect(sample.hooks.promptInjections.length, 1);
      expect(sample.hooks.regexRules.length, 1);
      expect(sample.hooks.slashCommands.first.name, '/effort-high');
      expect(sample.logs.length, 1);
      expect(sample.hooks.toJson()['macros'], {'mood': '温柔'});
    });

    testWidgets('PluginCenterScreen 在 360px 窄屏与 1280px 桌面端零溢出并可打开控制面板',
        (tester) async {
      final seededPlugin = TavernPluginModel.fromJson({
        'id': 'plg_demo',
        'slug': 'thinking-effort-studio',
        'name': '原生思考与流式档位控制',
        'version': '1.0.0',
        'author': '墨屿官方',
        'description': '快捷槽位与思考控制档位',
        'homePage': '',
        'sourceType': 'builtin_template',
        'sourceUrl': 'thinking-effort-studio',
        'runtimeType': 'declarative',
        'entryJs': '',
        'entryCss': '',
        'hasSandboxUi': false,
        'supportsRequestOverrides': true,
        'isSettingsBackup': false,
        'sandboxUrl': '',
        'isEnabled': true,
        'loadOrder': 100,
        'settings': {'activeSlot': 'slot_stream_med'},
        'hooks': {
          'requestOverrides': {
            'respectTavernSettings': false,
            'thinkingMode': 'control',
            'reasoningEffort': 'medium',
            'stream': true,
          },
        },
        'logs': [
          {
            'ts': '2026-12-25T19:30:00Z',
            'level': 'info',
            'stage': 'install',
            'message': '模板安装成功',
          },
        ],
      });
      final seedState = PluginCenterState(
        activeModel: 'gemini-4-hydrogen',
        plugins: [seededPlugin],
        templates: [
          const PluginTemplateInfo(
            templateId: 'st-compat-inspector',
            slug: 'st-compat-inspector',
            name: 'SillyTavern 兼容桥自检工具',
            version: '1.0.0',
            author: '墨屿官方',
            description: '验证沙盒 ES 模块导入',
            runtimeKind: 'hybrid',
            tags: ['ST JS 沙盒'],
            installed: false,
          ),
        ],
      );

      for (final size in const [Size(360, 780), Size(1280, 860)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pluginCenterProvider.overrideWith(
                () => _FakePluginCenterNotifier(seedState),
              ),
            ],
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.values.first),
              home: const PluginCenterScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('原生思考与流式档位控制'), findsOneWidget);
        expect(find.textContaining('gemini-4-hydrogen'), findsOneWidget);
        expect(find.byKey(const Key('plugin_install_url_btn')), findsOneWidget);
        expect(find.byKey(const Key('plugin_install_file_btn')), findsOneWidget);

        // 打开插件详情控制面板并切换至钩子与日志页签
        await tester.tap(find.byKey(const Key('plugin_open_thinking-effort-studio')));
        await tester.pumpAndSettle();
        expect(find.text('槽3 流式（均衡思考）'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('原生思考模式'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('原生思考模式'), findsOneWidget);

        await tester.tap(find.text('钩子与规则'));
        await tester.pumpAndSettle();
        expect(find.text('提示词注入规则 (0)'), findsOneWidget);

        await tester.tap(find.textContaining('日志 ('));
        await tester.pumpAndSettle();
        expect(find.text('模板安装成功'), findsOneWidget);

        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('ChatInputBar 输入 / 时自动合并展示第三方插件自定义斜杠指令与 /plugins 入口',
        (tester) async {
      tester.view.physicalSize = const Size(420, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var openedPlugins = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTavernTheme(TavernThemePreset.values.first),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatInputBar(
                isGenerating: false,
                accentColor: const Color(0xFFFB7299),
                blur: 10,
                onSend: (_) {},
                onSendVoice: (_, __) {},
                onStop: () {},
                onOpenPlugins: () => openedPlugins = true,
                pluginSlashCommands: const [
                  PluginSlashCommand(
                    name: '/effort-high',
                    description: '高思考深度推理提示',
                    template: '((OOC: 深度推理))',
                    pluginName: '原生思考与流式档位控制',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '/effort');
      await tester.pumpAndSettle();
      expect(find.text('/effort-high'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, '/plug');
      await tester.pumpAndSettle();
      expect(find.text('/plugins'), findsOneWidget);

      await tester.tap(find.text('/plugins'));
      await tester.pumpAndSettle();
      expect(openedPlugins, isTrue);
    });

    testWidgets('设置备份 JSON 插件详情不渲染重叠的酒馆思考/流式档位，并提供一键迁移到主插件',
        (tester) async {
      final nyMainPlugin = TavernPluginModel.fromJson({
        'id': 'plg_ny_main',
        'slug': 'ny-bagu-remover',
        'name': 'Ny八股去除器',
        'version': '1.0.5',
        'author': 'Naya1-1',
        'description': '自动去除常见 AI 八股',
        'sourceType': 'git_url',
        'sourceUrl': 'https://github.com/Naya1-1/Ny-bagu-remover',
        'runtimeType': 'sillytavern_js',
        'entryJs': 'index.js',
        'hasSandboxUi': true,
        'supportsRequestOverrides': false,
        'isSettingsBackup': false,
        'sandboxUrl': '/api/plugins/sandbox/plg_ny_main/host.html?stoken=demo',
        'isEnabled': true,
        'loadOrder': 100,
        'settings': {},
        'hooks': {},
      });
      final nyBackupPlugin = TavernPluginModel.fromJson({
        'id': 'plg_ny_bak',
        'slug': 'ny-bagu-backup',
        'name': 'Ny八股去除器-设置备份',
        'version': '1.0.0',
        'author': '第三方作者',
        'description': '设置备份文件',
        'sourceType': 'json',
        'runtimeType': 'declarative',
        'entryJs': '',
        'hasSandboxUi': false,
        'supportsRequestOverrides': false,
        'isSettingsBackup': true,
        'sandboxUrl': '',
        'isEnabled': true,
        'loadOrder': 100,
        'settings': {'autoClean': true, 'threshold': 3},
        'hooks': {},
      });
      final seedState = PluginCenterState(
        activeModel: 'gemini-4-hydrogen',
        plugins: [nyMainPlugin, nyBackupPlugin],
      );

      tester.view.physicalSize = const Size(420, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pluginCenterProvider.overrideWith(
              () => _FakePluginCenterNotifier(seedState),
            ),
          ],
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.values.first),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    key: const Key('open_backup_detail_btn'),
                    onPressed: () => showPluginDetailDialog(
                      ctx,
                      plugin: nyBackupPlugin,
                    ),
                    child: const Text('打开备份详情'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open_backup_detail_btn')));
      await tester.pumpAndSettle();

      // 关键断言：默认跟随酒馆原生参数，绝不强行挂载酒馆重叠的快捷档位/原生思考模式；
      // 同时展示插件自带配置项可视化调节开关与一键迁移按钮；打开覆盖开关后可按需展开覆盖控件。
      expect(find.text('快捷档位'), findsNothing);
      expect(find.text('原生思考模式'), findsNothing);
      expect(find.text('输出传输模式'), findsNothing);
      expect(find.text('跟随酒馆原生参数（避免设置重叠）'), findsOneWidget);
      expect(find.textContaining('识别为插件设置备份'), findsOneWidget);
      expect(find.text('导入到「Ny八股去除器」'), findsOneWidget);
      expect(find.text('插件自带参数快速调节'), findsOneWidget);
      expect(find.text('autoClean'), findsOneWidget);

      // 打开「允许本插件覆盖」正向开关后，立刻展开插件思考与传输覆盖参数卡
      await tester.tap(find.byKey(const Key('plugin_allow_override_switch')));
      await tester.pumpAndSettle();
      expect(find.text('已允许本插件覆盖酒馆思考 / 流式 / 采样参数'), findsOneWidget);
      expect(find.text('插件思考与传输覆盖参数'), findsOneWidget);
    });

    testWidgets('FloatingPluginOverlay 在窄屏与桌面端展示可拖拽悬浮球并支持展开/收起非模态脚本浮窗',
        (tester) async {
      final sbPluginA = TavernPluginModel.fromJson({
        'id': 'plg_twintail',
        'slug': 'twintail',
        'name': '双马尾插件',
        'version': '5.5.22',
        'author': '社区开发者',
        'sourceType': 'zip',
        'runtimeType': 'sillytavern_js',
        'entryJs': 'index.js',
        'hasSandboxUi': true,
        'supportsRequestOverrides': false,
        'isSettingsBackup': false,
        'sandboxUrl': '/api/plugins/sandbox/plg_twintail/host.html?stoken=demo1',
        'isEnabled': true,
        'loadOrder': 50,
        'settings': {},
        'hooks': {},
      });
      final sbPluginB = TavernPluginModel.fromJson({
        'id': 'plg_izumi',
        'slug': 'izumi',
        'name': '泉此方设置',
        'version': '1.2.0',
        'author': 'Izumi_0923',
        'sourceType': 'zip',
        'runtimeType': 'sillytavern_js',
        'entryJs': 'index.js',
        'hasSandboxUi': true,
        'supportsRequestOverrides': false,
        'isSettingsBackup': false,
        'sandboxUrl': '/api/plugins/sandbox/plg_izumi/host.html?stoken=demo2',
        'isEnabled': true,
        'loadOrder': 60,
        'settings': {},
        'hooks': {},
      });
      final seedState = PluginCenterState(
        activeModel: 'gemini-4-hydrogen',
        plugins: [sbPluginA, sbPluginB],
      );

      for (final size in const [Size(360, 780), Size(1280, 820)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pluginCenterProvider.overrideWith(
                () => _FakePluginCenterNotifier(seedState),
              ),
            ],
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.values.first),
              home: const Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(child: Text('聊天正文舞台')),
                    FloatingPluginOverlay(
                      characterId: 'char_demo',
                      topClearance: 68,
                      bottomClearance: 98,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('floating_plugin_dock_pill')), findsOneWidget);
        expect(find.text('脚本浮窗 (2)'), findsOneWidget);

        // 点击悬浮球展开非模态脚本浮窗
        await tester.tap(find.byKey(const Key('floating_plugin_dock_pill')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byKey(const Key('floating_plugin_window')), findsOneWidget);
        expect(find.text('双马尾插件 v5.5.22'), findsOneWidget);
        expect(find.text('泉此方设置'), findsOneWidget);

        // 点击最小化按钮收起回悬浮球
        await tester.tap(find.byKey(const Key('floating_plugin_minimize_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('floating_plugin_window')), findsNothing);
        expect(find.byKey(const Key('floating_plugin_dock_pill')), findsOneWidget);
      }

      // 验证桌面端展开右侧 306px 控制面板时，传入 rightClearance=332 后悬浮球自动避让，不遮挡右栏
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pluginCenterProvider.overrideWith(
              () => _FakePluginCenterNotifier(seedState),
            ),
          ],
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.values.first),
            home: const Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Center(child: Text('桌面端聊天舞台')),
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
      final dockRect =
          tester.getRect(find.byKey(const Key('floating_plugin_dock_pill')));
      expect(dockRect.right, lessThanOrEqualTo(1280.0 - 332.0 + 1.0));

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });
}
