import 'package:flutter/services.dart';

/// 调用 Android 原生 PackageManager 动态切换手机桌面 Launcher 图标
class AndroidDynamicIcon {
  static const MethodChannel _channel =
      MethodChannel('icu.moyubooks.tavern/app_icon');

  /// [styleName] 取值：'girl'（默认少女图标）或 'blondePrince'（金发帅哥图标）
  static Future<bool> setAppIcon(String styleName) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'setAppIcon',
        <String, dynamic>{'style': styleName},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
