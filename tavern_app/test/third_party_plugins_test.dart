import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_input_bar.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_center_screen.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';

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
        'sandboxUrl': '',
        'isEnabled': true,
        'loadOrder': 100,
        'settings': {'activeSlot': 'slot_stream_med'},
        'hooks': {
          'requestOverrides': {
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
  });
}
