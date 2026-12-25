import 'package:flutter/material.dart';

Widget buildPluginSandboxView({
  required String sandboxUrl,
  VoidCallback? onStateSynced,
  ValueChanged<String>? onSlashCommand,
  VoidCallback? onChatMutated,
  VoidCallback? onPresetChanged,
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
