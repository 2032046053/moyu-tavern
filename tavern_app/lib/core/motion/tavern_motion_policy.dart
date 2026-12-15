import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 全站统一动效降级与无障碍偏好治理策略（P0-6）：
/// - 尊重操作系统级「减少动态效果」（`MediaQuery.disableAnimations`），不再在组件内部强行覆写；
/// - 同时支持玩家在应用内手动开启「低动效/省电模式」，统一降级动态立绘、流光边框、极光背景与光标粒子。
class TavernMotionPolicy {
  TavernMotionPolicy._();

  static const String _prefKey = 'tavern_reduce_motion_enabled';

  /// 应用内用户手动开启的低动效开关（与系统减少动效偏好取逻辑或）
  static final ValueNotifier<bool> userReduceMotion = ValueNotifier<bool>(false);
  static bool _loaded = false;

  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(_prefKey) ?? false;
      if (userReduceMotion.value != saved) {
        userReduceMotion.value = saved;
      }
    } catch (_) {}
  }

  static Future<void> setUserReduceMotion(bool enabled) async {
    _loaded = true;
    userReduceMotion.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKey, enabled);
    } catch (_) {}
  }

  /// 是否应启用减少动效（系统级减少动效 或 应用内手动开启低动效模式）
  static bool reduceMotion(BuildContext context) {
    final sysDisabled = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return sysDisabled || userReduceMotion.value;
  }

  /// 是否允许播放动态立绘/动态头像动画
  static bool shouldAnimatePortrait(BuildContext context) =>
      !reduceMotion(context);

  /// 是否允许播放桌面影院氛围粒子/极光/流光边框循环动画
  static bool shouldAnimateCinemaFx(BuildContext context) =>
      !reduceMotion(context);

  static void resetForTest() {
    _loaded = false;
    userReduceMotion.value = false;
  }

  static void scheduleWarmup() {
    unawaited(ensureLoaded());
  }
}
