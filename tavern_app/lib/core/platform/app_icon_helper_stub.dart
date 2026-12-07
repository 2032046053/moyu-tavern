import 'package:android_dynamic_icon/android_dynamic_icon.dart';

/// Android / 移动端调用原生插件动态切换手机桌面启动图标
Future<void> applyAppIcon(String styleName, String webIconUrl) async {
  try {
    await AndroidDynamicIcon.setAppIcon(styleName);
  } catch (_) {}
}
