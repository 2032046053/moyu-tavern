import 'package:flutter/material.dart';

import 'plugin_sandbox_view_stub.dart'
    if (dart.library.io) 'plugin_sandbox_view_io.dart'
    if (dart.library.js_interop) 'plugin_sandbox_view_web.dart' as impl;

/// 规范化比较两个插件沙盒 URL 是否指向同一个加载目标：
/// - 忽略会随 `GET /api/plugins` 刷新而滚动签发的临时鉴权参数 `stoken`，
///   彻底杜绝「插件同步设置 -> 前端拉取最新列表 -> 换发新 stoken -> WebView/iframe 误重载 -> 再次同步」的无限闪烁死循环；
/// - 保留插件路径、`theme`、`floating`、`characterId` 与手动刷新计数器 `_r`，确保切插件/切角色/点刷新仍即时生效。
bool isSameSandboxTargetUrl(String a, String b) {
  final rawA = a.trim();
  final rawB = b.trim();
  if (rawA == rawB) return true;
  if (rawA.isEmpty || rawB.isEmpty) return false;
  final uriA = Uri.tryParse(rawA);
  final uriB = Uri.tryParse(rawB);
  if (uriA == null || uriB == null) return rawA == rawB;
  if (uriA.scheme != uriB.scheme ||
      uriA.host != uriB.host ||
      uriA.port != uriB.port ||
      uriA.path != uriB.path) {
    return false;
  }
  final paramsA = Map<String, String>.from(uriA.queryParameters)
    ..remove('stoken');
  final paramsB = Map<String, String>.from(uriB.queryParameters)
    ..remove('stoken');
  if (paramsA.length != paramsB.length) return false;
  for (final entry in paramsA.entries) {
    if (paramsB[entry.key] != entry.value) return false;
  }
  return true;
}

/// 从插件沙盒自动提取的脚本自带悬浮球视觉元数据（用于把沙盒内悬浮球直接抬升渲染到聊天窗口）
@immutable
class PluginFloatingBallMeta {
  const PluginFloatingBallMeta({
    required this.pluginId,
    this.iconUrl = '',
    this.label = '',
    this.bgColor = '',
    this.hasTrigger = true,
  });

  final String pluginId;
  final String iconUrl;
  final String label;
  final String bgColor;
  final bool hasTrigger;

  bool get hasVisualIcon => iconUrl.trim().isNotEmpty;

  factory PluginFloatingBallMeta.fromJson(Map<String, dynamic> j) {
    return PluginFloatingBallMeta(
      pluginId: (j['pluginId'] ?? '').toString().trim(),
      iconUrl: (j['iconUrl'] ?? '').toString().trim(),
      label: (j['label'] ?? '').toString().trim(),
      bgColor: (j['bgColor'] ?? '').toString().trim(),
      hasTrigger: j['hasTrigger'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'pluginId': pluginId,
        'iconUrl': iconUrl,
        'label': label,
        'bgColor': bgColor,
        'hasTrigger': hasTrigger,
      };
}

/// 跨平台 SillyTavern 第三方扩展沙盒宿主视图：
/// - Windows 桌面端：Edge WebView2（webview_windows）
/// - Android 客户端：原生 Android WebView（icu.moyubooks.tavern/plugin_sandbox）
/// - Web 浏览器：同源隔离 iframe（sandbox="allow-scripts allow-forms allow-same-origin"）
class PluginSandboxView extends StatelessWidget {
  const PluginSandboxView({
    super.key,
    required this.sandboxUrl,
    this.isVisible = true,
    this.chatRevision = 0,
    this.activePresetId = '',
    this.onStateSynced,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
    this.onFloatingBallMeta,
  });

  final String sandboxUrl;
  final bool isVisible;
  final int chatRevision;
  final String activePresetId;
  final VoidCallback? onStateSynced;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;
  final ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta;

  @override
  Widget build(BuildContext context) {
    return impl.buildPluginSandboxView(
      sandboxUrl: sandboxUrl,
      isVisible: isVisible,
      chatRevision: chatRevision,
      activePresetId: activePresetId,
      onStateSynced: onStateSynced,
      onSlashCommand: onSlashCommand,
      onChatMutated: onChatMutated,
      onPresetChanged: onPresetChanged,
      onFloatingBallMeta: onFloatingBallMeta,
    );
  }
}
