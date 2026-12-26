import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/plugin_sandbox_view.dart';

void main() {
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
}
