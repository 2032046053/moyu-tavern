import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/plugin_controller.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/floating_plugin_overlay.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view.dart';

const _tinyPngDataUri =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

class _FakePluginCenterNotifier extends PluginCenterNotifier {
  _FakePluginCenterNotifier(this._seed);

  final PluginCenterState _seed;

  @override
  PluginCenterState build() => _seed;

  @override
  Future<void> syncFromServer() async {}

  @override
  Future<void> syncFromServerSilent() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('PluginSandboxView 防无限重载 URL 归一化判定测试', () {
    test('仅滚动签发的 stoken 变化时视为同一沙盒目标，绝不触发 WebView/iframe 闪烁重载', () {
      const url1 =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_123/host.html?stoken=eyJ_OLD_TOKEN_1&theme=dark&floating=1&characterId=char_1&_r=0';
      const url2 =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_123/host.html?stoken=eyJ_NEW_TOKEN_2&theme=dark&floating=1&characterId=char_1&_r=0';
      expect(isSameSandboxTargetUrl(url1, url2), isTrue);
    });

    test('手动刷新(_r变化)、切换插件、切换角色或切换深浅主题时返回 false 正常触发重载', () {
      const base =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_123/host.html?stoken=tok1&theme=dark&floating=1&characterId=char_1&_r=0';
      const refreshed =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_123/host.html?stoken=tok1&theme=dark&floating=1&characterId=char_1&_r=1';
      const otherPlugin =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_999/host.html?stoken=tok1&theme=dark&floating=1&characterId=char_1&_r=0';
      const otherChar =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_123/host.html?stoken=tok1&theme=dark&floating=1&characterId=char_2&_r=0';
      const lightTheme =
          'https://tavern.moyubooks.icu/api/plugins/sandbox/plg_123/host.html?stoken=tok1&theme=light&floating=1&characterId=char_1&_r=0';

      expect(isSameSandboxTargetUrl(base, refreshed), isFalse);
      expect(isSameSandboxTargetUrl(base, otherPlugin), isFalse);
      expect(isSameSandboxTargetUrl(base, otherChar), isFalse);
      expect(isSameSandboxTargetUrl(base, lightTheme), isFalse);
    });
  });

  group('聊天窗悬浮球抬升与保活零销毁沙盒池回归测试', () {
    testWidgets(
      '脚本图标悬浮球抬升到聊天窗、收起后保活沙盒零销毁、多插件瞬切且 360px/1280px 零溢出',
      (WidgetTester tester) async {
        final pluginA = TavernPluginModel.fromJson(const {
          'id': 'plg_twintail',
          'slug': 'twintail',
          'name': '双马尾插件',
          'version': '5.6.24',
          'author': '酒馆助手',
          'description': '思考与抗截断控制',
          'isEnabled': true,
          'hasSandboxUi': true,
          'sandboxUrl': '/api/plugins/sandbox/plg_twintail/host.html?stoken=tokA',
        });
        final pluginB = TavernPluginModel.fromJson(const {
          'id': 'plg_nybagu',
          'slug': 'nybagu',
          'name': 'Ny八股去除器',
          'version': '1.0.5',
          'author': 'Ny',
          'description': '去八股文风优化',
          'isEnabled': true,
          'hasSandboxUi': true,
          'sandboxUrl': '/api/plugins/sandbox/plg_nybagu/host.html?stoken=tokB',
        });
        final seedState = PluginCenterState(
          plugins: [pluginA, pluginB],
        );

        for (final size in [const Size(360, 780), const Size(1280, 860)]) {
          SharedPreferences.setMockInitialValues(<String, Object>{});
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          final container = ProviderContainer(
            overrides: [
              pluginCenterProvider.overrideWith(
                () => _FakePluginCenterNotifier(seedState),
              ),
            ],
          );

          // 模拟沙盒检测到双马尾插件自带图标悬浮球并回传元数据
          container.read(floatingPluginProvider.notifier).updateBallMeta(
                const PluginFloatingBallMeta(
                  pluginId: 'plg_twintail',
                  iconUrl: _tinyPngDataUri,
                  label: '双马尾插件',
                  hasTrigger: true,
                ),
              );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: buildTavernTheme(TavernThemePreset.starlightOracle),
                home: Scaffold(
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      const Center(child: Text('聊天舞台')),
                      FloatingPluginOverlay(
                        characterId: 'char_vtb',
                        topClearance: 68,
                        bottomClearance: 108,
                        rightClearance: size.width >= 960 ? 332 : 12,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 1) 抬升到聊天窗的双马尾圆形图标悬浮球可见，且桌面端严格避让右侧 332px 控制台
          final orbFinder =
              find.byKey(const Key('floating_plugin_orb_plg_twintail'));
          expect(orbFinder, findsOneWidget);
          expect(find.byKey(const Key('floating_plugin_dock_pill')),
              findsOneWidget);
          if (size.width >= 960) {
            final orbRect = tester.getRect(orbFinder);
            expect(orbRect.right, lessThanOrEqualTo(1280.0 - 332.0 + 1.0));
          }

          // 2) 点击圆形悬浮球直接打开双马尾插件浮窗
          await tester.tap(orbFinder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('floating_plugin_window')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('float_sb_plg_twintail_0')),
            findsOneWidget,
          );

          // 3) 切换到 Ny八股去除器，验证双插件同时留在保活 IndexedStack 中，且仅当前可见标签处于高刷活跃态
          await tester.tap(find.text('Ny八股去除器'));
          await tester.pump();
          expect(tester.takeException(), isNull);
          final twintailInactiveSb = tester.widget<PluginSandboxView>(
            find.byKey(
              const Key('float_sb_plg_twintail_0'),
              skipOffstage: false,
            ),
          );
          final nyActiveSb = tester.widget<PluginSandboxView>(
            find.byKey(
              const Key('float_sb_plg_nybagu_0'),
              skipOffstage: false,
            ),
          );
          expect(twintailInactiveSb.isVisible, isFalse);
          expect(nyActiveSb.isVisible, isTrue);

          // 4) 点击最小化按钮收起回悬浮球：浮窗对外不可见，保活沙盒自动切入低能耗 isVisible=false（0ms 秒开）
          await tester
              .tap(find.byKey(const Key('floating_plugin_minimize_btn')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('floating_plugin_window')),
            findsNothing,
          );
          final minimizedNySb = tester.widget<PluginSandboxView>(
            find.byKey(
              const Key('float_sb_plg_nybagu_0'),
              skipOffstage: false,
            ),
          );
          expect(minimizedNySb.isVisible, isFalse);
          expect(orbFinder, findsOneWidget);

          container.dispose();
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );
  });

  group('Windows 原生 WebView2 宿主防弹窗闪烁与防失焦不变量回归', () {
    test('本地 webview_windows 与 win32_window 守护原生宿主窗口绝不随插件点击闪现', () {
      final pluginCc =
          File('packages/webview_windows/windows/webview_windows_plugin.cc');
      final webviewCc = File('packages/webview_windows/windows/webview.cc');
      final win32Cpp = File('windows/runner/win32_window.cpp');

      expect(pluginCc.existsSync(), isTrue);
      expect(webviewCc.existsSync(), isTrue);
      expect(win32Cpp.existsSync(), isTrue);

      final pluginSrc = pluginCc.readAsStringSync();
      expect(pluginSrc, contains('GetAncestor(flutter_view_hwnd, GA_ROOT)'));
      expect(pluginSrc, contains('WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS | WS_CLIPCHILDREN'));
      expect(pluginSrc, contains('WM_WINDOWPOSCHANGING'));
      expect(pluginSrc, contains('MA_NOACTIVATE'));

      final webviewSrc = webviewCc.readAsStringSync();
      expect(webviewSrc, contains('put_AreDefaultScriptDialogsEnabled(FALSE)'));
      expect(webviewSrc, contains('put_IsGeneralAutofillEnabled(FALSE)'));
      expect(webviewSrc, contains('put_IsPasswordAutosaveEnabled(FALSE)'));
      expect(webviewSrc, contains('put_AreBrowserAcceleratorKeysEnabled(FALSE)'));
      expect(webviewSrc, contains('last_cursor_pos_'));

      final win32Src = win32Cpp.readAsStringSync();
      expect(win32Src, contains('kWmNcUahDrawCaption'));
      expect(win32Src, contains('kWmNcUahDrawFrame'));
      expect(win32Src, contains('0x00AE'));
      expect(win32Src, contains('0x00AF'));
    });
  });
}
