import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../presets/presentation/preset_controller.dart';
import '../domain/tavern_plugin.dart';
import 'plugin_controller.dart';
import 'widgets/floating_plugin_overlay.dart';
import 'widgets/plugin_sandbox_view.dart';

/// 打开第三方插件交互面板（支持 SillyTavern JS 隔离沙盒、原生思考与快捷槽位面板、声明式钩子编辑与运行日志）
Future<void> showPluginDetailDialog(
  BuildContext context, {
  required TavernPluginModel plugin,
  String? activeCharacterId,
}) async {
  final isDesktop = isDesktopTavernLayout(context);
  if (isDesktop) {
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820, maxHeight: 780),
          child: _PluginDetailBody(
            initialPlugin: plugin,
            activeCharacterId: activeCharacterId,
            asDialog: true,
          ),
        ),
      ),
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.92,
      child: _PluginDetailBody(
        initialPlugin: plugin,
        activeCharacterId: activeCharacterId,
        asDialog: false,
      ),
    ),
  );
}

class _PluginDetailBody extends ConsumerStatefulWidget {
  const _PluginDetailBody({
    required this.initialPlugin,
    this.activeCharacterId,
    required this.asDialog,
  });

  final TavernPluginModel initialPlugin;
  final String? activeCharacterId;
  final bool asDialog;

  @override
  ConsumerState<_PluginDetailBody> createState() => _PluginDetailBodyState();
}

class _PluginDetailBodyState extends ConsumerState<_PluginDetailBody>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  late TavernPluginModel _plugin;
  late PluginHooksConfig _draftHooks;
  late Map<String, dynamic> _draftSettings;
  bool _saving = false;
  bool _checkingUpdate = false;
  int _sandboxReloadNonce = 0;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _plugin = widget.initialPlugin;
    _draftHooks = widget.initialPlugin.hooks;
    _draftSettings = Map<String, dynamic>.from(widget.initialPlugin.settings);
    _refreshDetail();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshDetail() async {
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final full = await ref
          .read(pluginCenterProvider.notifier)
          .fetchDetail(_plugin.id);
      if (!mounted) return;
      setState(() {
        _plugin = full;
        _draftHooks = full.hooks;
        _draftSettings = Map<String, dynamic>.from(full.settings);
      });
    } catch (_) {}
  }

  String _resolvedSandboxUrl(bool isDark) {
    final raw = _plugin.sandboxUrl.trim();
    if (raw.isEmpty) return '';
    final base = raw.startsWith('http://') || raw.startsWith('https://')
        ? raw
        : '${TavernApiClient.instance.baseUrl}$raw';
    final sep = base.contains('?') ? '&' : '?';
    final charPart = (widget.activeCharacterId ?? '').trim().isNotEmpty
        ? '&characterId=${Uri.encodeQueryComponent(widget.activeCharacterId!.trim())}'
        : '';
    return '$base${sep}theme=${isDark ? "dark" : "light"}$charPart&_r=$_sandboxReloadNonce';
  }

  Future<void> _saveChanges({bool? toggleEnabled, bool clearLogs = false}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final updated = await ref.read(pluginCenterProvider.notifier).updatePlugin(
            _plugin.id,
            isEnabled: toggleEnabled,
            hooks: _draftHooks,
            settings: _draftSettings,
            clearLogs: clearLogs,
          );
      if (!mounted) return;
      setState(() {
        _plugin = updated;
        _draftHooks = updated.hooks;
        _draftSettings = Map<String, dynamic>.from(updated.settings);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            clearLogs ? '已清空插件运行日志' : '已保存插件「${updated.name}」配置',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkRemoteUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final res = await ref
          .read(pluginCenterProvider.notifier)
          .checkRemoteUpdate(_plugin.id);
      if (!mounted) return;
      setState(() {
        _plugin = res.plugin;
        _sandboxReloadNonce++;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('检查更新失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _importSettingsFromFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final bytes = picked.files.first.bytes;
      if (bytes == null || bytes.isEmpty) return;
      final rawJson = utf8.decode(bytes, allowMalformed: true);
      setState(() => _saving = true);
      final updated = await ref
          .read(pluginCenterProvider.notifier)
          .importSettingsBackup(_plugin.id, rawJson: rawJson, merge: true);
      if (!mounted) return;
      setState(() {
        _plugin = updated;
        _draftHooks = updated.hooks;
        _draftSettings = Map<String, dynamic>.from(updated.settings);
        _sandboxReloadNonce++;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已将配置备份导入至「${updated.name}」并刷新沙盒')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入配置备份失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _exportSettingsToClipboard() async {
    try {
      String jsonText;
      if (TavernApiClient.instance.hasToken) {
        final res = await ref
            .read(pluginCenterProvider.notifier)
            .exportSettingsBackup(_plugin.id);
        jsonText = res.exportJson;
      } else {
        jsonText = const JsonEncoder.withIndent('  ').convert(_draftSettings);
      }
      await Clipboard.setData(ClipboardData(text: jsonText));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已复制「${_plugin.name}」配置备份 JSON 到剪贴板')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出配置失败：$e')),
      );
    }
  }

  Future<void> _migrateBackupToTargetPlugin(TavernPluginModel target) async {
    if (_saving || _draftSettings.isEmpty) return;
    setState(() => _saving = true);
    try {
      await ref.read(pluginCenterProvider.notifier).importSettingsBackup(
            target.id,
            settings: _draftSettings,
            merge: true,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已将配置备份同步到「${target.name}」（原备份条目可按需卸载清理）'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('同步配置失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _applyQuickSlot({
    required String slotId,
    required String thinkingMode,
    required String effort,
    required bool? stream,
  }) {
    setState(() {
      _draftSettings['activeSlot'] = slotId;
      _draftHooks = _draftHooks.copyWith(
        requestOverrides: _draftHooks.requestOverrides.copyWith(
          respectTavernSettings: false,
          thinkingMode: thinkingMode,
          reasoningEffort: effort,
          stream: stream,
          clearStream: stream == null,
        ),
      );
    });
  }

  Future<void> _saveCurrentAsCustomSlot() async {
    final rawSlots = _draftSettings['customSlots'];
    final slots = rawSlots is List
        ? rawSlots.whereType<Map<String, dynamic>>().map((e) => Map<String, dynamic>.from(e)).toList()
        : <Map<String, dynamic>>[];
    if (slots.length >= 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('最多可保存 10 个自定义槽位')),
      );
      return;
    }
    final ov = _draftHooks.requestOverrides;
    final nextIdx = slots.length + 1;
    final slot = <String, dynamic>{
      'id': 'custom_${DateTime.now().millisecondsSinceEpoch}',
      'label': '自定义 $nextIdx',
      'thinkingMode': ov.thinkingMode,
      'reasoningEffort': ov.reasoningEffort,
      'stream': ov.stream,
    };
    slots.add(slot);
    setState(() {
      _draftSettings['customSlots'] = slots;
      _draftSettings['activeSlot'] = slot['id'];
    });
    await _saveChanges();
  }

  Future<void> _showAddPromptInjectionDialog() async {
    final nameCtrl = TextEditingController(text: '自定义提示词规则');
    final contentCtrl = TextEditingController();
    var position = 'system_suffix';
    var role = 'system';
    var depth = 1;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('新增提示词注入规则'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: '规则名称',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: position,
                  decoration: const InputDecoration(
                    labelText: '注入位置',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'system_prefix', child: Text('系统提示词顶部（静态区）')),
                    DropdownMenuItem(value: 'system_suffix', child: Text('系统提示词末尾')),
                    DropdownMenuItem(value: 'before_last_user', child: Text('最新用户消息之前')),
                    DropdownMenuItem(value: 'after_last_user', child: Text('对话末尾（后置指令）')),
                    DropdownMenuItem(value: 'depth', child: Text('按深度插入（Depth）')),
                  ],
                  onChanged: (v) => setDlg(() => position = v ?? 'system_suffix'),
                ),
                if (position == 'depth') ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Text('插入深度：'),
                      Expanded(
                        child: Slider(
                          value: depth.toDouble(),
                          min: 0,
                          max: 12,
                          divisions: 12,
                          label: '$depth',
                          onChanged: (v) => setDlg(() => depth = v.round()),
                        ),
                      ),
                      Text('$depth'),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: role,
                  decoration: const InputDecoration(
                    labelText: '消息角色',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'system', child: Text('system')),
                    DropdownMenuItem(value: 'user', child: Text('user')),
                    DropdownMenuItem(value: 'assistant', child: Text('assistant')),
                  ],
                  onChanged: (v) => setDlg(() => role = v ?? 'system'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: contentCtrl,
                  minLines: 3,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    labelText: '注入内容（支持 {{char}} / {{user}} 与插件宏）',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
          ],
        ),
      ),
    );
    if (ok == true && contentCtrl.text.trim().isNotEmpty) {
      setState(() {
        _draftHooks = _draftHooks.copyWith(
          promptInjections: [
            ..._draftHooks.promptInjections,
            PluginPromptInjection(
              id: 'inj_${DateTime.now().millisecondsSinceEpoch}',
              name: nameCtrl.text.trim().isEmpty ? '注入规则' : nameCtrl.text.trim(),
              position: position,
              role: role,
              depth: depth,
              content: contentCtrl.text.trim(),
            ),
          ],
        );
      });
    }
    nameCtrl.dispose();
    contentCtrl.dispose();
  }

  Future<void> _showAddRegexDialog() async {
    final nameCtrl = TextEditingController(text: '正文替换规则');
    final findCtrl = TextEditingController(text: '/\\n{3,}/g');
    final replaceCtrl = TextEditingController(text: '\\n\\n');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新增 SillyTavern 正则规则'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: '脚本名称',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: findCtrl,
                decoration: const InputDecoration(
                  labelText: '匹配正则（如 /pattern/gi）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: replaceCtrl,
                decoration: const InputDecoration(
                  labelText: '替换为（支持留空删除）',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
        ],
      ),
    );
    if (ok == true && findCtrl.text.trim().isNotEmpty) {
      setState(() {
        _draftHooks = _draftHooks.copyWith(
          regexRules: [
            ..._draftHooks.regexRules,
            PluginRegexRule(
              id: 'rx_${DateTime.now().millisecondsSinceEpoch}',
              scriptName: nameCtrl.text.trim().isEmpty ? '正则规则' : nameCtrl.text.trim(),
              findRegex: findCtrl.text.trim(),
              replaceString: replaceCtrl.text,
            ),
          ],
        );
      });
    }
    nameCtrl.dispose();
    findCtrl.dispose();
    replaceCtrl.dispose();
  }

  Future<void> _showAddSlashCommandDialog() async {
    final nameCtrl = TextEditingController(text: '/my-cmd');
    final descCtrl = TextEditingController(text: '插入快捷指令模板');
    final tplCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新增自定义斜杠指令'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: '指令名（如 /scene-check）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(
                  labelText: '指令说明',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: tplCtrl,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '触发后填入输入框的模板文本',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
        ],
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      final clean = nameCtrl.text.trim().startsWith('/')
          ? nameCtrl.text.trim()
          : '/${nameCtrl.text.trim()}';
      setState(() {
        _draftHooks = _draftHooks.copyWith(
          slashCommands: [
            ..._draftHooks.slashCommands,
            PluginSlashCommand(
              name: clean,
              description: descCtrl.text.trim().isEmpty ? '插件指令' : descCtrl.text.trim(),
              template: tplCtrl.text.trim(),
            ),
          ],
        );
      });
    }
    nameCtrl.dispose();
    descCtrl.dispose();
    tplCtrl.dispose();
  }

  Widget _buildRespectTavernBanner(TavernThemeTokens tokens) {
    final ov = _draftHooks.requestOverrides;
    final allowOverride = !ov.respectTavernSettings;
    return Material(
      key: const Key('plugin_respect_tavern_card'),
      color: allowOverride
          ? const Color(0xFFF59E0B).withOpacityCompat(0.11)
          : const Color(0xFF38BDF8).withOpacityCompat(0.10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: allowOverride
              ? const Color(0xFFF59E0B).withOpacityCompat(0.42)
              : const Color(0xFF38BDF8).withOpacityCompat(0.32),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: SwitchListTile.adaptive(
          key: const Key('plugin_allow_override_switch'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            allowOverride
                ? '已允许本插件覆盖酒馆思考 / 流式 / 采样参数'
                : '跟随酒馆原生参数（避免设置重叠）',
            style: TextStyle(
              fontSize: 13.2,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            allowOverride
                ? '本插件下方的思考档位、流式模式或采样参数将优先于酒馆默认预设生效。'
                : '默认仅执行本插件的面板、提示词注入、正则与宏；思考档位/温度/流式由酒馆原生设置控制，打开此开关可按需开启插件覆盖。',
            style: TextStyle(
              fontSize: 11.8,
              height: 1.4,
              color: tokens.secondaryText,
            ),
          ),
          value: allowOverride,
          onChanged: (allow) {
            setState(() {
              _draftHooks = _draftHooks.copyWith(
                requestOverrides: ov.copyWith(respectTavernSettings: !allow),
              );
            });
          },
        ),
      ),
    );
  }

  /// 插件自带 JSON 配置项可视化编辑区（支持开关、数字与文本键直接修改保存）
  Widget _buildEditableSettingsEntries(TavernThemeTokens tokens) {
    final editableEntries = _draftSettings.entries
        .where((e) => !e.key.startsWith('__') && e.key != 'customSlots' && e.key != 'activeSlot')
        .where((e) => e.value is bool || e.value is num || e.value is String)
        .take(24)
        .toList();
    if (editableEntries.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Text(
          '插件自带参数快速调节',
          style: TextStyle(
            fontSize: 12.6,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 6),
        ...editableEntries.map((entry) {
          final k = entry.key;
          final v = entry.value;
          if (v is bool) {
            return SwitchListTile.adaptive(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: Text(
                k,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.6, color: tokens.primaryText),
              ),
              value: v,
              onChanged: (next) => setState(() => _draftSettings[k] = next),
            );
          }
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextFormField(
              key: ValueKey('setting_field_${_plugin.id}_$k'),
              initialValue: v.toString(),
              keyboardType: v is num ? TextInputType.number : TextInputType.text,
              style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
              decoration: InputDecoration(
                labelText: k,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onChanged: (raw) {
                if (v is int) {
                  final parsed = int.tryParse(raw.trim());
                  if (parsed != null) _draftSettings[k] = parsed;
                } else if (v is double) {
                  final parsed = double.tryParse(raw.trim());
                  if (parsed != null) _draftSettings[k] = parsed;
                } else {
                  _draftSettings[k] = raw;
                }
              },
            ),
          );
        }),
      ],
    );
  }

  /// 通用原生规则 / 配置备份插件概览面板（不强行展示酒馆自带思考/流式/槽位控件，彻底避免设置重叠）
  Widget _buildGeneralOverviewPanel(TavernThemeTokens tokens) {
    final allPlugins = ref.watch(pluginCenterProvider).plugins;
    final targetSandboxPlugins = allPlugins
        .where((p) => p.id != _plugin.id && p.hasSandboxUi)
        .toList();
    final settingKeys = _draftSettings.keys.toList();
    final ruleSummary = <String>[
      '提示词注入 ${_draftHooks.promptInjections.length} 条',
      '正则脚本 ${_draftHooks.regexRules.length} 条',
      '自定义宏 ${_draftHooks.macros.length} 项',
      '斜杠指令 ${_draftHooks.slashCommands.length} 条',
    ];

    return ListView(
      key: const Key('plugin_general_overview_panel'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      children: [
        // 插件总开关
        Material(
          color: _plugin.isEnabled
              ? const Color(0xFF10B981).withOpacityCompat(0.11)
              : tokens.surfaceGlass,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: _plugin.isEnabled
                  ? const Color(0xFF10B981).withOpacityCompat(0.36)
                  : tokens.glassBorder,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(
                _plugin.isEnabled ? '插件总开关 已开启' : '插件总开关 已关闭',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              subtitle: Text(
                _plugin.description.isNotEmpty
                    ? _plugin.description
                    : '开启后仅执行本插件自身的规则与配置，不会干扰酒馆原生采样参数。',
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              value: _plugin.isEnabled,
              onChanged: (v) => _saveChanges(toggleEnabled: v),
            ),
          ),
        ),
        const SizedBox(height: 12),

        // 与酒馆原生参数隔离防重叠开关（开启后可按需展开思考/流式覆盖控件，不再永久隐藏）
        _buildRespectTavernBanner(tokens),
        if (!_draftHooks.requestOverrides.respectTavernSettings) ...[
          const SizedBox(height: 12),
          _buildOverrideControlsCard(tokens),
        ],
        const SizedBox(height: 12),

        // 规则统计卡
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.scaffoldBg.withOpacityCompat(0.55),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前插件能力摘要',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: ruleSummary.map((txt) {
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.accent.withOpacityCompat(0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      txt,
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w600,
                        color: tokens.accent,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),

        // 若为设置备份 JSON 或包含自定义配置键，展示配置内容并支持一键迁移导入到对应沙盒插件
        if (_plugin.isSettingsBackup || settingKeys.isNotEmpty) ...[
          const SizedBox(height: 12),
          Material(
            color: tokens.scaffoldBg.withOpacityCompat(0.55),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: tokens.accent.withOpacityCompat(0.28)),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.settings_backup_restore_rounded,
                      size: 16,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _plugin.isSettingsBackup
                            ? '识别为插件设置备份（含 ${settingKeys.length} 项配置键）'
                            : '已存储插件配置项（${settingKeys.length} 项）',
                        style: TextStyle(
                          fontSize: 13.2,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _exportSettingsToClipboard,
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: const Text('复制 JSON', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                if (targetSandboxPlugins.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    '可直接将此配置备份一键同步至已安装的对应脚本插件：',
                    style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: targetSandboxPlugins.map((target) {
                      return FilledButton.tonalIcon(
                        key: Key('plugin_migrate_to_${target.slug}'),
                        onPressed: _saving
                            ? null
                            : () => _migrateBackupToTargetPlugin(target),
                        icon: const Icon(Icons.drive_file_move_rounded, size: 15),
                        label: Text(
                          '导入到「${target.name}」',
                          style: const TextStyle(fontSize: 12.2),
                        ),
                      );
                    }).toList(),
                  ),
                ],
                _buildEditableSettingsEntries(tokens),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 180),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacityCompat(tokens.isDark ? 0.25 : 0.05),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      const JsonEncoder.withIndent('  ').convert(_draftSettings),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildNativeControlPanel(TavernThemeTokens tokens, String activeModel) {
    final ov = _draftHooks.requestOverrides;
    final activeSlot = (_draftSettings['activeSlot'] ?? '').toString();
    final customSlots = _draftSettings['customSlots'] is List
        ? (_draftSettings['customSlots'] as List).whereType<Map<String, dynamic>>().toList()
        : const <Map<String, dynamic>>[];

    const quickSlots = <({String id, String label, String mode, String effort, bool? stream})>[
      (id: 'slot_stream_follow', label: '槽1 默认（流式）', mode: 'follow', effort: '', stream: true),
      (id: 'slot_stream_high', label: '槽2 流式（高思考）', mode: 'control', effort: 'high', stream: true),
      (id: 'slot_stream_med', label: '槽3 流式（均衡思考）', mode: 'control', effort: 'medium', stream: true),
      (id: 'slot_stream_low', label: '槽4 流式（轻量思考）', mode: 'control', effort: 'low', stream: true),
      (id: 'slot_stream_off', label: '槽5 流式（关闭思考）', mode: 'disable', effort: 'none', stream: true),
      (id: 'slot_nonstream', label: '槽6 非流式（整段返回）', mode: 'follow', effort: '', stream: false),
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      children: [
        // 当前模型识别卡
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.scaffoldBg.withOpacityCompat(0.55),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前模型识别',
                      style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      activeModel.isEmpty ? '未配置模型' : activeModel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _refreshDetail,
                child: const Text('重新读取'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 总开关
        Material(
          color: _plugin.isEnabled
              ? const Color(0xFF10B981).withOpacityCompat(0.11)
              : tokens.surfaceGlass,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: _plugin.isEnabled
                  ? const Color(0xFF10B981).withOpacityCompat(0.36)
                  : tokens.glassBorder,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(
                _plugin.isEnabled ? '插件总开关 已开启' : '插件总开关 已关闭',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              subtitle: Text(
                '开启后本插件的思考档位、流式模式、提示词注入与正则规则将按序生效',
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              value: _plugin.isEnabled,
              onChanged: (v) => _saveChanges(toggleEnabled: v),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _buildRespectTavernBanner(tokens),
        const SizedBox(height: 14),

        // 快捷档位
        Text(
          '快捷档位',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: quickSlots.map((slot) {
            final selected = activeSlot == slot.id;
            return ChoiceChip(
              label: Text(slot.label, style: const TextStyle(fontSize: 12.2)),
              selected: selected,
              onSelected: (_) => _applyQuickSlot(
                slotId: slot.id,
                thinkingMode: slot.mode,
                effort: slot.effort,
                stream: slot.stream,
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),

        // 自定义槽位
        Row(
          children: [
            Text(
              '自定义槽 (${customSlots.length}/10)',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _saveCurrentAsCustomSlot,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('存为自定义槽'),
            ),
          ],
        ),
        if (customSlots.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: customSlots.map((slot) {
              final id = (slot['id'] ?? '').toString();
              final label = (slot['label'] ?? '自定义槽').toString();
              return InputChip(
                label: Text(label, style: const TextStyle(fontSize: 12.2)),
                selected: activeSlot == id,
                onSelected: (_) => _applyQuickSlot(
                  slotId: id,
                  thinkingMode: (slot['thinkingMode'] ?? 'follow').toString(),
                  effort: (slot['reasoningEffort'] ?? '').toString(),
                  stream: slot['stream'] is bool ? slot['stream'] as bool : null,
                ),
                onDeleted: () {
                  setState(() {
                    _draftSettings['customSlots'] = customSlots
                        .where((e) => (e['id'] ?? '').toString() != id)
                        .toList();
                  });
                },
              );
            }).toList(),
          ),
        ],
        const SizedBox(height: 16),

        // 原生思考控制
        Text(
          '原生思考模式',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '控制发送给上游兼容接口的 reasoning_effort 参数：跟随预设不做干预、档位控制按下方等级下发、禁止则下发 none。',
          style: TextStyle(fontSize: 12, color: tokens.secondaryText),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in const [
              ('follow', '跟随预设'),
              ('control', '思考控制'),
              ('disable', '禁止思考'),
            ])
              ChoiceChip(
                label: Text(item.$2),
                selected: ov.thinkingMode == item.$1,
                onSelected: (_) {
                  setState(() {
                    _draftHooks = _draftHooks.copyWith(
                      requestOverrides: ov.copyWith(
                        thinkingMode: item.$1,
                        reasoningEffort: item.$1 == 'control' && ov.reasoningEffort.isEmpty
                            ? 'medium'
                            : (item.$1 == 'disable' ? 'none' : ov.reasoningEffort),
                      ),
                    );
                  });
                },
              ),
          ],
        ),
        if (ov.thinkingMode == 'control') ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: const ['minimal', 'low', 'medium', 'high'].contains(ov.reasoningEffort)
                ? ov.reasoningEffort
                : 'medium',
            dropdownColor: tokens.surfaceElevated,
            decoration: const InputDecoration(
              labelText: '思考控制档位 (Effort Level)',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 'minimal', child: Text('minimal（极轻）')),
              DropdownMenuItem(value: 'low', child: Text('low（轻量）')),
              DropdownMenuItem(value: 'medium', child: Text('medium（推荐均衡）')),
              DropdownMenuItem(value: 'high', child: Text('high（深度推理）')),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _draftHooks = _draftHooks.copyWith(
                  requestOverrides: ov.copyWith(reasoningEffort: v),
                );
              });
            },
          ),
        ],
        const SizedBox(height: 14),

        // 输出流式模式
        Text(
          '输出传输模式',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('跟随默认（流式）'),
              selected: ov.stream == null,
              onSelected: (_) => setState(() {
                _draftHooks = _draftHooks.copyWith(
                  requestOverrides: ov.copyWith(clearStream: true),
                );
              }),
            ),
            ChoiceChip(
              label: const Text('强制流式输出'),
              selected: ov.stream == true,
              onSelected: (_) => setState(() {
                _draftHooks = _draftHooks.copyWith(
                  requestOverrides: ov.copyWith(stream: true),
                );
              }),
            ),
            ChoiceChip(
              label: const Text('非流式（整段返回）'),
              selected: ov.stream == false,
              onSelected: (_) => setState(() {
                _draftHooks = _draftHooks.copyWith(
                  requestOverrides: ov.copyWith(stream: false),
                );
              }),
            ),
          ],
        ),
      ],
    );
  }

  /// 可复用「插件覆盖酒馆思考/流式/抗截断/预填充参数」设置卡（仅在用户主动打开覆盖开关或思考专控插件中展示）
  Widget _buildOverrideControlsCard(TavernThemeTokens tokens) {
    final ov = _draftHooks.requestOverrides;
    return Material(
      color: tokens.scaffoldBg.withOpacityCompat(0.55),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: const Color(0xFFF59E0B).withOpacityCompat(0.32)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '插件思考与传输覆盖参数',
            style: TextStyle(
              fontSize: 13.2,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in const [
                ('follow', '跟随预设'),
                ('control', '思考控制'),
                ('disable', '禁止思考'),
              ])
                ChoiceChip(
                  label: Text(item.$2),
                  selected: ov.thinkingMode == item.$1,
                  onSelected: (_) {
                    setState(() {
                      _draftHooks = _draftHooks.copyWith(
                        requestOverrides: ov.copyWith(
                          thinkingMode: item.$1,
                          reasoningEffort:
                              item.$1 == 'control' && ov.reasoningEffort.isEmpty
                                  ? 'medium'
                                  : (item.$1 == 'disable'
                                      ? 'none'
                                      : ov.reasoningEffort),
                        ),
                      );
                    });
                  },
                ),
            ],
          ),
          if (ov.thinkingMode == 'control') ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: const ['minimal', 'low', 'medium', 'high']
                      .contains(ov.reasoningEffort)
                  ? ov.reasoningEffort
                  : 'medium',
              dropdownColor: tokens.surfaceElevated,
              decoration: const InputDecoration(
                labelText: '思考控制档位 (Effort Level)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'minimal', child: Text('minimal（极轻）')),
                DropdownMenuItem(value: 'low', child: Text('low（轻量）')),
                DropdownMenuItem(value: 'medium', child: Text('medium（推荐均衡）')),
                DropdownMenuItem(value: 'high', child: Text('high（深度推理）')),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  _draftHooks = _draftHooks.copyWith(
                    requestOverrides: ov.copyWith(reasoningEffort: v),
                  );
                });
              },
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('跟随默认（流式）'),
                selected: ov.stream == null,
                onSelected: (_) => setState(() {
                  _draftHooks = _draftHooks.copyWith(
                    requestOverrides: ov.copyWith(clearStream: true),
                  );
                }),
              ),
              ChoiceChip(
                label: const Text('强制流式输出'),
                selected: ov.stream == true,
                onSelected: (_) => setState(() {
                  _draftHooks = _draftHooks.copyWith(
                    requestOverrides: ov.copyWith(stream: true),
                  );
                }),
              ),
              ChoiceChip(
                label: const Text('非流式（整段返回）'),
                selected: ov.stream == false,
                onSelected: (_) => setState(() {
                  _draftHooks = _draftHooks.copyWith(
                    requestOverrides: ov.copyWith(stream: false),
                  );
                }),
              ),
            ],
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildAdvancedOverridesCard(TavernThemeTokens tokens) {
    final ov = _draftHooks.requestOverrides;
    return Material(
      color: tokens.scaffoldBg.withOpacityCompat(0.55),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: tokens.glassBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(top: 6, bottom: 10),
            initiallyExpanded: ov.sessionIdMode != 'off' ||
                ov.antiTruncation ||
                ov.assistantPrefill.trim().isNotEmpty,
            title: Text(
              '高级运行覆盖（会话编号 / 自动抗截断 / 尾部预填充）',
              style: TextStyle(
                fontSize: 12.6,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '会话编号 (SESSION-ID)',
                  style: TextStyle(
                    fontSize: 11.8,
                    fontWeight: FontWeight.w600,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final item in const [
                      ('off', '关闭'),
                      ('fixed', '固定（保留前缀缓存）'),
                      ('random', '每轮随机'),
                    ])
                      ChoiceChip(
                        label: Text(item.$2),
                        selected: ov.sessionIdMode == item.$1,
                        onSelected: (_) => setState(() {
                          _draftHooks = _draftHooks.copyWith(
                            requestOverrides:
                                ov.copyWith(sessionIdMode: item.$1),
                          );
                        }),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  '自动抗截断续接',
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  '上游输出因长度上限截断时自动无缝续接一次并合并正文',
                  style: TextStyle(
                    fontSize: 11.2,
                    color: tokens.secondaryText,
                  ),
                ),
                value: ov.antiTruncation,
                onChanged: (val) => setState(() {
                  _draftHooks = _draftHooks.copyWith(
                    requestOverrides: ov.copyWith(antiTruncation: val),
                  );
                }),
              ),
              const SizedBox(height: 6),
              TextFormField(
                key: ValueKey(
                  'prefill_${_plugin.id}_${ov.respectTavernSettings}',
                ),
                initialValue: ov.assistantPrefill,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: '尾部预填充（Assistant Prefill，留空不启用）',
                  hintText: '例如：*夜色微凉，{{char}}微微抬头……',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (val) {
                  _draftHooks = _draftHooks.copyWith(
                    requestOverrides: ov.copyWith(assistantPrefill: val),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHooksEditorTab(TavernThemeTokens tokens) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      children: [
        _buildRespectTavernBanner(tokens),
        if (!_draftHooks.requestOverrides.respectTavernSettings) ...[
          const SizedBox(height: 12),
          _buildOverrideControlsCard(tokens),
        ],
        const SizedBox(height: 14),
        // 1. 提示词注入
        Row(
          children: [
            Expanded(
              child: Text(
                '提示词注入规则 (${_draftHooks.promptInjections.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _showAddPromptInjectionDialog,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('添加注入'),
            ),
          ],
        ),
        if (_draftHooks.promptInjections.isEmpty)
          Text(
            '暂无提示词注入规则，可添加系统前缀/末尾/深度注入。',
            style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
          )
        else
          ..._draftHooks.promptInjections.map((inj) {
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              color: tokens.scaffoldBg.withOpacityCompat(0.55),
              child: ListTile(
                dense: true,
                title: Text(
                  '${inj.name} [${inj.position}/${inj.role}]',
                  style: TextStyle(fontWeight: FontWeight.w600, color: tokens.primaryText),
                ),
                subtitle: Text(
                  inj.content,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  onPressed: () {
                    setState(() {
                      _draftHooks = _draftHooks.copyWith(
                        promptInjections: _draftHooks.promptInjections
                            .where((e) => e.id != inj.id)
                            .toList(),
                      );
                    });
                  },
                ),
              ),
            );
          }),
        const Divider(height: 24),

        // 2. SillyTavern 正则规则
        Row(
          children: [
            Expanded(
              child: Text(
                'SillyTavern 正则脚本 (${_draftHooks.regexRules.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _showAddRegexDialog,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('添加正则'),
            ),
          ],
        ),
        if (_draftHooks.regexRules.isEmpty)
          Text(
            '暂无正则脚本。支持直接上传 SillyTavern 正则 JSON 或手动添加。',
            style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
          )
        else
          ..._draftHooks.regexRules.map((rx) {
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              color: tokens.scaffoldBg.withOpacityCompat(0.55),
              child: ListTile(
                dense: true,
                title: Text(
                  rx.scriptName,
                  style: TextStyle(fontWeight: FontWeight.w600, color: tokens.primaryText),
                ),
                subtitle: Text(
                  '${rx.findRegex}  ->  ${rx.replaceString.isEmpty ? "(删除)" : rx.replaceString}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  onPressed: () {
                    setState(() {
                      _draftHooks = _draftHooks.copyWith(
                        regexRules: _draftHooks.regexRules
                            .where((e) => e.id != rx.id)
                            .toList(),
                      );
                    });
                  },
                ),
              ),
            );
          }),
        const Divider(height: 24),

        // 3. 自定义斜杠指令
        Row(
          children: [
            Expanded(
              child: Text(
                '自定义斜杠指令 (${_draftHooks.slashCommands.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _showAddSlashCommandDialog,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('添加指令'),
            ),
          ],
        ),
        if (_draftHooks.slashCommands.isEmpty)
          Text(
            '暂无自定义斜杠指令，添加后会自动出现在聊天室输入 / 面板中。',
            style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
          )
        else
          ..._draftHooks.slashCommands.map((cmd) {
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              color: tokens.scaffoldBg.withOpacityCompat(0.55),
              child: ListTile(
                dense: true,
                title: Text(
                  '${cmd.name}  -  ${cmd.description}',
                  style: TextStyle(fontWeight: FontWeight.w600, color: tokens.primaryText),
                ),
                subtitle: Text(
                  cmd.template,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  onPressed: () {
                    setState(() {
                      _draftHooks = _draftHooks.copyWith(
                        slashCommands: _draftHooks.slashCommands
                            .where((e) => e.name != cmd.name)
                            .toList(),
                      );
                    });
                  },
                ),
              ),
            );
          }),
        if (!_draftHooks.requestOverrides.respectTavernSettings) ...[
          const SizedBox(height: 12),
          _buildAdvancedOverridesCard(tokens),
        ],
      ],
    );
  }

  Widget _buildLogsTab(TavernThemeTokens tokens) {
    final logs = _plugin.logs.reversed.toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Text(
                '近期运行记录 (${logs.length})',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: logs.isEmpty ? null : () => _saveChanges(clearLogs: true),
                icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                label: const Text('清空日志'),
              ),
            ],
          ),
        ),
        Expanded(
          child: logs.isEmpty
              ? Center(
                  child: Text(
                    '暂无运行日志',
                    style: TextStyle(color: tokens.secondaryText),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                  itemCount: logs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (_, idx) {
                    final log = logs[idx];
                    final isErr = log.level == 'error';
                    return Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: tokens.scaffoldBg.withOpacityCompat(0.55),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isErr
                              ? Colors.redAccent.withOpacityCompat(0.5)
                              : tokens.glassBorder,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '[${log.stage}] ${log.ts.replaceFirst("T", " ").split(".").first}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: isErr ? Colors.redAccent : tokens.accent,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            log.message,
                            style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final activeModel = ref.watch(pluginCenterProvider).activeModel;
    final sandboxUrl = _resolvedSandboxUrl(tokens.isDark);

    return Container(
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: widget.asDialog
            ? BorderRadius.circular(20)
            : const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border.all(color: tokens.glassBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // 顶部标题栏
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            _plugin.name,
                            style: TextStyle(
                              fontSize: 16.2,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: tokens.accent.withOpacityCompat(0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'v${_plugin.version}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: tokens.accent,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: (_plugin.isEnabled
                                      ? const Color(0xFF10B981)
                                      : tokens.secondaryText)
                                  .withOpacityCompat(0.15),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _plugin.isEnabled ? '运行中' : '已停用',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: _plugin.isEnabled
                                    ? const Color(0xFF10B981)
                                    : tokens.secondaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${_plugin.runtimeLabel} | 作者：${_plugin.author}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.8, color: tokens.secondaryText),
                      ),
                    ],
                  ),
                ),
                if (_plugin.hasSandboxUi && sandboxUrl.isNotEmpty)
                  IconButton(
                    key: const Key('plugin_popout_floating_btn'),
                    tooltip: '以聊天悬浮窗打开（边聊边调）',
                    onPressed: () {
                      ref
                          .read(floatingPluginProvider.notifier)
                          .openPlugin(_plugin.id);
                      Navigator.of(context).pop();
                    },
                    icon: Icon(
                      Icons.picture_in_picture_alt_rounded,
                      size: 19,
                      color: tokens.accent,
                    ),
                  ),
                IconButton(
                  key: const Key('plugin_import_settings_btn'),
                  tooltip: '导入配置备份 (.json)',
                  onPressed: _saving ? null : _importSettingsFromFile,
                  icon: const Icon(Icons.upload_file_rounded, size: 19),
                ),
                if (_plugin.sourceType == 'git_url')
                  IconButton(
                    tooltip: '检查远程更新',
                    onPressed: _checkingUpdate ? null : _checkRemoteUpdate,
                    icon: _checkingUpdate
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.system_update_alt_rounded, size: 19),
                  ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),

          TabBar(
            controller: _tabCtrl,
            indicatorColor: tokens.accent,
            labelColor: tokens.primaryText,
            unselectedLabelColor: tokens.secondaryText,
            tabs: [
              Tab(
                text: _plugin.hasSandboxUi
                    ? '插件面板（沙盒）'
                    : (_plugin.supportsRequestOverrides ? '思考与流式控制' : '插件概览'),
              ),
              const Tab(text: '钩子与规则'),
              Tab(text: '日志 (${_plugin.logs.length})'),
            ],
          ),

          Expanded(
            child: TabBarView(
              controller: _tabCtrl,
              children: [
                _plugin.hasSandboxUi && sandboxUrl.isNotEmpty
                    ? _KeepAliveSandboxPane(
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'SillyTavern 扩展隔离沙盒（支持悬浮球直挂聊天窗与 TavernHelper 预设接口）',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ),
                                  TextButton.icon(
                                    key: const Key('plugin_dock_to_chat_btn'),
                                    onPressed: () {
                                      ref
                                          .read(floatingPluginProvider.notifier)
                                          .openPlugin(_plugin.id);
                                      Navigator.of(context).pop();
                                    },
                                    icon: Icon(
                                      Icons.picture_in_picture_alt_rounded,
                                      size: 14.5,
                                      color: tokens.accent,
                                    ),
                                    label: Text(
                                      '悬浮到聊天窗',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: tokens.accent,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  TextButton.icon(
                                    onPressed: () =>
                                        setState(() => _sandboxReloadNonce++),
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 15,
                                    ),
                                    label: const Text(
                                      '刷新沙盒',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: PluginSandboxView(
                                key: ValueKey(
                                  'sb_${_plugin.id}_$_sandboxReloadNonce',
                                ),
                                sandboxUrl: sandboxUrl,
                                isVisible: _tabCtrl.index == 0,
                                onStateSynced: () => _refreshDetail(),
                                onPresetChanged: () => unawaited(
                                  ref
                                      .read(presetLibraryProvider.notifier)
                                      .refresh(),
                                ),
                                onFloatingBallMeta: (meta) => ref
                                    .read(floatingPluginProvider.notifier)
                                    .updateBallMeta(meta),
                              ),
                            ),
                          ],
                        ),
                      )
                    : (_plugin.supportsRequestOverrides
                        ? _buildNativeControlPanel(tokens, activeModel)
                        : _buildGeneralOverviewPanel(tokens)),
                _buildHooksEditorTab(tokens),
                _buildLogsTab(tokens),
              ],
            ),
          ),

          // 底部操作栏
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: tokens.glassBorder)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '启用状态：${_plugin.isEnabled ? "已开启" : "已关闭"} | 规则数：${_draftHooks.promptInjections.length + _draftHooks.regexRules.length}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  key: const Key('plugin_detail_save_btn'),
                  onPressed: _saving ? null : () => _saveChanges(),
                  icon: _saving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: Text(_saving ? '保存中…' : '保存配置'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KeepAliveSandboxPane extends StatefulWidget {
  const _KeepAliveSandboxPane({required this.child});

  final Widget child;

  @override
  State<_KeepAliveSandboxPane> createState() => _KeepAliveSandboxPaneState();
}

class _KeepAliveSandboxPaneState extends State<_KeepAliveSandboxPane>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
