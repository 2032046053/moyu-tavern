import 'package:flutter/material.dart';

import 'plugin_sandbox_view_stub.dart'
    if (dart.library.io) 'plugin_sandbox_view_io.dart'
    if (dart.library.js_interop) 'plugin_sandbox_view_web.dart' as impl;

/// 跨平台 SillyTavern 第三方扩展沙盒宿主视图：
/// - Windows 桌面端：Edge WebView2（webview_windows）
/// - Android 客户端：原生 Android WebView（icu.moyubooks.tavern/plugin_sandbox）
/// - Web 浏览器：同源隔离 iframe（sandbox="allow-scripts allow-forms allow-same-origin"）
class PluginSandboxView extends StatelessWidget {
  const PluginSandboxView({
    super.key,
    required this.sandboxUrl,
    this.onStateSynced,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
  });

  final String sandboxUrl;
  final VoidCallback? onStateSynced;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;

  @override
  Widget build(BuildContext context) {
    return impl.buildPluginSandboxView(
      sandboxUrl: sandboxUrl,
      onStateSynced: onStateSynced,
      onSlashCommand: onSlashCommand,
      onChatMutated: onChatMutated,
      onPresetChanged: onPresetChanged,
    );
  }
}
