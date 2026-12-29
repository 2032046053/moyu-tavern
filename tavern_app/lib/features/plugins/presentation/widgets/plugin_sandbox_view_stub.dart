import 'package:flutter/material.dart';

import 'plugin_sandbox_view.dart'
    show PluginFloatingBallMeta, PluginSandboxController;

Widget buildPluginSandboxView({
  required String sandboxUrl,
  bool isVisible = true,
  int chatRevision = 0,
  String activePresetId = '',
  PluginSandboxController? controller,
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
  ValueChanged<PluginFloatingBallMeta>? onFloatingBallMeta,
}) {
  return const Center(
    child: Padding(
      padding: EdgeInsets.all(20),
      child: Text(
        '插件沙盒视图在运行环境加载后自动启用。',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13),
      ),
    ),
  );
}
