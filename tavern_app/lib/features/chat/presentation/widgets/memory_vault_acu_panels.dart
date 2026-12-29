import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 奶·数据库 II · 仪表盘视图（运行概览 5 状态卡 + 全局 8 大核心开关）
class MemoryVaultDashboardPane extends StatelessWidget {
  const MemoryVaultDashboardPane({
    super.key,
    required this.tokens,
    required this.accentColor,
    required this.config,
    required this.dashboard,
    required this.busy,
    required this.onToggleSwitch,
    required this.onNavigateSection,
  });

  final TavernThemeTokens tokens;
  final Color accentColor;
  final Map<String, dynamic> config;
  final Map<String, dynamic> dashboard;
  final bool busy;
  final void Function(String key, bool value) onToggleSwitch;
  final void Function(int sectionIndex) onNavigateSection;

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;
    final overviewCard = _buildOverviewCard();
    final switchesCard = _buildSwitchesCard();

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (isWide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 11, child: overviewCard),
              const SizedBox(width: 12),
              Expanded(flex: 10, child: switchesCard),
            ],
          )
        else ...[
          overviewCard,
          const SizedBox(height: 12),
          switchesCard,
        ],
      ],
    );
  }

  Widget _buildOverviewCard() {
    Map<String, dynamic> sec(String k) =>
        Map<String, dynamic>.from((dashboard[k] as Map?) ?? const {});

    final items = <({
      String title,
      IconData icon,
      Map<String, dynamic> data,
      int targetSection,
    })>[
      (title: 'API', icon: Icons.api_rounded, data: sec('api'), targetSection: 3),
      (
        title: '表格更新',
        icon: Icons.table_chart_outlined,
        data: sec('tableUpdate'),
        targetSection: 2,
      ),
      (
        title: 'SQL 模式',
        icon: Icons.storage_rounded,
        data: sec('sqlMode'),
        targetSection: 1,
      ),
      (
        title: '交火向量',
        icon: Icons.hub_outlined,
        data: sec('vector'),
        targetSection: 3,
      ),
      (
        title: '运行日志',
        icon: Icons.receipt_long_rounded,
        data: sec('runtimeLogs'),
        targetSection: 6,
      ),
    ];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.dashboard_customize_rounded, size: 17, color: accentColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '运行概览',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              Text(
                config['masterEnabled'] != false ? '接管中' : '已暂停',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: config['masterEnabled'] != false
                      ? (tokens.isDark
                          ? Colors.tealAccent.shade400
                          : const Color(0xFF0F766E))
                      : (tokens.isDark
                          ? Colors.amberAccent
                          : const Color(0xFFB45309)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final item in items) ...[
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => onNavigateSection(item.targetSection),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
                decoration: BoxDecoration(
                  color: tokens.surfaceGlass.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: tokens.glassBorder.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      item.icon,
                      size: 16,
                      color: item.data['ready'] == true
                          ? (tokens.isDark
                              ? Colors.tealAccent.shade400
                              : const Color(0xFF0F766E))
                          : tokens.secondaryText,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            (item.data['detail'] ?? '等待载入状态…').toString(),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.secondaryText,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: (item.data['ready'] == true
                                ? Colors.teal
                                : Colors.blueGrey)
                            .withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: (item.data['ready'] == true
                                  ? (tokens.isDark
                                      ? Colors.tealAccent
                                      : const Color(0xFF0F766E))
                                  : (tokens.isDark
                                      ? Colors.white24
                                      : Colors.black26))
                              .withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        (item.data['badge'] ?? '待检查').toString(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: item.data['ready'] == true
                              ? (tokens.isDark
                                  ? Colors.tealAccent.shade200
                                  : const Color(0xFF0F766E))
                              : tokens.secondaryText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildSwitchesCard() {
    final defs = <({String key, String title, String subtitle, bool defVal})>[
      (
        key: 'masterEnabled',
        title: '启用数据库接管',
        subtitle: '数据库总开关。关闭后暂停全部自动填表与注入，完整保留配置与数据。',
        defVal: true,
      ),
      (
        key: 'autoExtract',
        title: '自动更新',
        subtitle: '开启后每轮 AI 回复完成按频率自动触发填表与纪要提取；关闭则仅手动更新。',
        defVal: false,
      ),
      (
        key: 'silentMode',
        title: '静默模式',
        subtitle: '开启后不再频繁弹出状态提示，异常仅记录至「高级工具 → 运行日志」。',
        defVal: false,
      ),
      (
        key: 'showStatusHud',
        title: '状态悬浮反馈',
        subtitle: '开启后在聊天界面展示记忆命中/压缩与配套脚本状态栏反馈。',
        defVal: true,
      ),
      (
        key: 'showRealWorkDetail',
        title: '显示真实工作内容',
        subtitle: '开启后展示当前正在更新的具体表名与 SQL 执行明细。',
        defVal: false,
      ),
      (
        key: 'zeroTkMode',
        title: '0TK 占用模式',
        subtitle: '开启后精简静态纪要并压低历史原文窗口，让超长剧情与导演插件极致省 Token。',
        defVal: false,
      ),
      (
        key: 'streamFill',
        title: '开启流式输出',
        subtitle: '辅助模型填表时优先采用流式接收，降低大模板长填表超时概率。',
        defVal: true,
      ),
      (
        key: 'plotAdvanceEnabled',
        title: '启用剧情推进（记忆召回）',
        subtitle: '保持开启以便每轮按召回算法与剧情推进指引为正文提供连贯记忆。',
        defVal: true,
      ),
    ];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.toggle_on_rounded, size: 18, color: accentColor),
              const SizedBox(width: 6),
              Text(
                '开关',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                for (final item in defs)
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 2),
                    activeThumbColor: accentColor,
                    title: Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                    subtitle: Text(
                      item.subtitle,
                      style: TextStyle(
                        fontSize: 11.3,
                        color: tokens.secondaryText,
                        height: 1.3,
                      ),
                    ),
                    value: config[item.key] is bool
                        ? config[item.key] as bool
                        : item.defVal,
                    onChanged: busy ? null : (v) => onToggleSwitch(item.key, v),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 奶·数据库 II · ACU 模板导入/预设/24表可视化编辑器面板
class MemoryVaultAcuWorkbenchPane extends StatefulWidget {
  const MemoryVaultAcuWorkbenchPane({
    super.key,
    required this.tokens,
    required this.accentColor,
    required this.config,
    required this.acuSheets,
    required this.acuSummary,
    required this.ddlStatus,
    required this.templatePresets,
    required this.busy,
    required this.onImportTemplateFile,
    required this.onImportHelperScriptFile,
    required this.onExportTemplate,
    required this.onApplyPreset,
    required this.onDeletePreset,
    required this.onTriggerSqlFill,
    required this.onMutateRow,
    required this.onUpdateSheetMeta,
  });

  final TavernThemeTokens tokens;
  final Color accentColor;
  final Map<String, dynamic> config;
  final Map<String, dynamic> acuSheets;
  final List<Map<String, dynamic>> acuSummary;
  final Map<String, dynamic> ddlStatus;
  final List<Map<String, dynamic>> templatePresets;
  final bool busy;
  final VoidCallback onImportTemplateFile;
  final VoidCallback onImportHelperScriptFile;
  final VoidCallback onExportTemplate;
  final void Function(String presetId) onApplyPreset;
  final void Function(String presetId) onDeletePreset;
  final void Function({required bool initOnly, List<String>? targetUids})
      onTriggerSqlFill;
  final Future<void> Function(
    String sheetKey,
    String op, {
    int? rowIndex,
    Map<String, dynamic>? data,
  }) onMutateRow;
  final Future<void> Function(
    String sheetKey,
    Map<String, dynamic> payload,
  ) onUpdateSheetMeta;

  @override
  State<MemoryVaultAcuWorkbenchPane> createState() =>
      _MemoryVaultAcuWorkbenchPaneState();
}

class _MemoryVaultAcuWorkbenchPaneState
    extends State<MemoryVaultAcuWorkbenchPane> {
  String _selectedSheetKey = '';
  bool _showSchemaEditor = false;

  @override
  void initState() {
    super.initState();
    _ensureSelectedSheet();
  }

  @override
  void didUpdateWidget(covariant MemoryVaultAcuWorkbenchPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ensureSelectedSheet();
  }

  void _ensureSelectedSheet() {
    if (widget.acuSummary.isEmpty) {
      _selectedSheetKey = '';
      return;
    }
    final exists = widget.acuSummary
        .any((s) => (s['uid'] ?? '').toString() == _selectedSheetKey);
    if (!exists) {
      _selectedSheetKey = (widget.acuSummary.first['uid'] ?? '').toString();
    }
  }

  Future<void> _openRowEditor({
    required String sheetKey,
    required String sheetName,
    required List<String> headers,
    int? editRowIndex,
    List<dynamic>? existingRow,
  }) async {
    final ctrls = <String, TextEditingController>{};
    for (var i = 1; i < headers.length; i++) {
      final col = headers[i];
      final initVal =
          (existingRow != null && i < existingRow.length && existingRow[i] != null)
              ? existingRow[i].toString()
              : '';
      ctrls[col] = TextEditingController(text: initVal);
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          editRowIndex == null
              ? '新增「$sheetName」记录'
              : '编辑「$sheetName」第 $editRowIndex 行',
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in ctrls.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: TextField(
                      controller: entry.value,
                      maxLines: null,
                      decoration: InputDecoration(
                        labelText: entry.key,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('校验并保存'),
          ),
        ],
      ),
    );
    if (ok == true) {
      final data = <String, dynamic>{
        for (final entry in ctrls.entries) entry.key: entry.value.text,
      };
      await widget.onMutateRow(
        sheetKey,
        editRowIndex == null ? 'insert' : 'update',
        rowIndex: editRowIndex,
        data: data,
      );
    }
    for (final c in ctrls.values) {
      c.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    final tplName = (widget.config['acuTemplateName'] ?? '').toString();
    final isSqlite = (widget.config['storageEngine'] ?? 'json') == 'sqlite';
    final ddlReady = widget.ddlStatus['ready'] == true;
    final totalTables = widget.acuSummary.length;

    final activeSheet = _selectedSheetKey.isNotEmpty &&
            widget.acuSheets[_selectedSheetKey] is Map
        ? Map<String, dynamic>.from(widget.acuSheets[_selectedSheetKey] as Map)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. 顶部模板导入导出 & 配套脚本包联动卡片
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: widget.accentColor.withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.inventory_2_outlined,
                      size: 17, color: widget.accentColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      tplName.isEmpty
                          ? '当前：原生默认多维表（$totalTables 张表）'
                          : '当前模板：$tplName（$totalTables 张表）',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (isSqlite && ddlReady
                              ? Colors.teal
                              : Colors.indigo)
                          .withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      isSqlite
                          ? (ddlReady ? 'SQLite DDL 校验通过' : 'SQLite 模式')
                          : 'JSON 模式',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isSqlite && ddlReady
                            ? (tokens.isDark
                                ? Colors.tealAccent.shade200
                                : const Color(0xFF0F766E))
                            : tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '原生兼容奶·数据库 II（ACU chatSheets v2）模板 JSON 与配套酒馆助手多脚本包（如 Aphrodite 24 表 + 角色监控/状态栏），导入即自动接入 AutoCardUpdaterAPI。',
                style: TextStyle(
                  fontSize: 11.5,
                  color: tokens.secondaryText,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: widget.busy ? null : widget.onImportTemplateFile,
                    icon: const Icon(Icons.upload_file_rounded, size: 16),
                    label: const Text('导入数据库模板 (.json)'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed:
                        widget.busy ? null : widget.onImportHelperScriptFile,
                    icon: const Icon(Icons.extension_rounded, size: 16),
                    label: const Text('导入配套脚本包 (.json)'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.busy ? null : widget.onExportTemplate,
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: const Text('导出 ACU 模板 JSON'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.busy
                        ? null
                        : () => widget.onTriggerSqlFill(initOnly: true),
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                    label: const Text('一键初始化空表'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.busy
                        ? null
                        : () => widget.onTriggerSqlFill(initOnly: false),
                    icon: const Icon(Icons.play_arrow_rounded, size: 16),
                    label: const Text('立即 SQL 填表'),
                  ),
                ],
              ),
              if (widget.templatePresets.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  '我的个人模板预设库（点击一键应用到当前对话）：',
                  style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: widget.templatePresets.map((p) {
                    final pid = (p['id'] ?? '').toString();
                    final pname = (p['name'] ?? '未命名').toString();
                    final cnt = p['tableCount'] ?? 0;
                    return InputChip(
                      label: Text('$pname ($cnt表)'),
                      onPressed:
                          widget.busy ? null : () => widget.onApplyPreset(pid),
                      onDeleted: widget.busy
                          ? null
                          : () => widget.onDeletePreset(pid),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. 表格清单选择器（支持 24+ 张表）
        if (widget.acuSummary.isNotEmpty) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: widget.acuSummary.map((item) {
                final uid = (item['uid'] ?? '').toString();
                final name = (item['name'] ?? uid).toString();
                final rowCount = item['rowCount'] ?? 0;
                final scriptManaged = item['scriptManaged'] == true;
                final hidden = item['injectIntoWorldbook'] == false;
                final selected = uid == _selectedSheetKey;
                final badge = scriptManaged
                    ? (hidden ? '脚本·隐身' : '脚本')
                    : (hidden ? '隐身' : 'LLM');
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    selected: selected,
                    label: Text('$name ($rowCount) · $badge'),
                    onSelected: (_) => setState(() {
                      _selectedSheetKey = uid;
                      _showSchemaEditor = false;
                    }),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),
        ],

        // 3. 选中表的可视化行编辑器 & 表结构查看/配置
        if (activeSheet != null) _buildSelectedSheetCard(activeSheet),
      ],
    );
  }

  Widget _buildSelectedSheetCard(Map<String, dynamic> sheet) {
    final tokens = widget.tokens;
    final uid = (sheet['uid'] ?? _selectedSheetKey).toString();
    final name = (sheet['name'] ?? uid).toString();
    final rawContent = (sheet['content'] as List?) ?? const [];
    final headers = rawContent.isNotEmpty && rawContent.first is List
        ? (rawContent.first as List).map((e) => e.toString()).toList()
        : <String>['row_id'];
    final rows = rawContent.length > 1
        ? rawContent.sublist(1).whereType<List>().toList()
        : <List<dynamic>>[];
    final sd = Map<String, dynamic>.from((sheet['sourceData'] as Map?) ?? {});
    final uc = Map<String, dynamic>.from((sheet['updateConfig'] as Map?) ?? {});
    final ec = Map<String, dynamic>.from((sheet['exportConfig'] as Map?) ?? {});
    final freq = int.tryParse('${uc['updateFrequency'] ?? -1}') ?? -1;
    final injectWb = ec['injectIntoWorldbook'] != false;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '表：$name（共 ${rows.length} 行 · ${headers.length - 1} 列）',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  freq == 0
                      ? '写者分离：仅脚本维护'
                      : (freq > 0 ? '每 $freq 轮 LLM 填表' : '跟随全局频率'),
                  style: const TextStyle(fontSize: 11),
                ),
              ),
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  injectWb ? '正文可见' : '正文隐身（防剧透）',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
              OutlinedButton.icon(
                onPressed: widget.busy
                    ? null
                    : () => _openRowEditor(
                          sheetKey: uid,
                          sheetName: name,
                          headers: headers,
                        ),
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('新增行'),
              ),
              if (freq != 0)
                OutlinedButton.icon(
                  onPressed: widget.busy
                      ? null
                      : () => widget.onTriggerSqlFill(
                            initOnly: false,
                            targetUids: [uid],
                          ),
                  icon: const Icon(Icons.bolt_rounded, size: 15),
                  label: const Text('仅填此表'),
                ),
              TextButton.icon(
                onPressed: () =>
                    setState(() => _showSchemaEditor = !_showSchemaEditor),
                icon: Icon(
                  _showSchemaEditor
                      ? Icons.expand_less_rounded
                      : Icons.tune_rounded,
                  size: 16,
                ),
                label: Text(_showSchemaEditor ? '收起表规则/DDL' : '表规则 / DDL'),
              ),
            ],
          ),
          if (_showSchemaEditor) ...[
            const SizedBox(height: 10),
            Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('注入正文上下文（取消则对剧情 LLM 隐身）',
                        style: TextStyle(fontSize: 12.5)),
                    value: injectWb,
                    onChanged: widget.busy
                        ? null
                        : (v) => widget.onUpdateSheetMeta(uid, {
                              'exportConfig': {...ec, 'injectIntoWorldbook': v},
                            }),
                  ),
                  SwitchListTile.adaptive(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('脚本独占维护（updateFrequency=0，禁止 LLM 自动写入）',
                        style: TextStyle(fontSize: 12.5)),
                    value: freq == 0,
                    onChanged: widget.busy
                        ? null
                        : (v) => widget.onUpdateSheetMeta(uid, {
                              'updateConfig': {...uc, 'updateFrequency': v ? 0 : -1},
                            }),
                  ),
                ],
              ),
            ),
            if ((sd['ddl'] ?? '').toString().trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('SQLite DDL 约束定义：',
                  style: TextStyle(fontSize: 11.5, color: tokens.secondaryText)),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  sd['ddl'].toString(),
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    height: 1.35,
                  ),
                ),
              ),
            ],
            if ((sd['note'] ?? '').toString().trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('表填写说明（note）：',
                  style: TextStyle(fontSize: 11.5, color: tokens.secondaryText)),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 160),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    sd['note'].toString(),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.secondaryText,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ],
          ],
          const SizedBox(height: 10),
          if (rows.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '当前表暂无数据行。点击上方「一键初始化空表」「新增行」，或在对话后自动触发填表 / 配套酒馆助手脚本计算写入。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 36,
                dataRowMinHeight: 36,
                dataRowMaxHeight: 72,
                columnSpacing: 14,
                columns: [
                  for (final h in headers)
                    DataColumn(
                      label: Text(
                        h,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: widget.accentColor,
                        ),
                      ),
                    ),
                  const DataColumn(label: Text('操作', style: TextStyle(fontSize: 12))),
                ],
                rows: [
                  for (var rIdx = 0; rIdx < rows.length; rIdx++)
                    DataRow(
                      cells: [
                        for (var cIdx = 0; cIdx < headers.length; cIdx++)
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 200),
                              child: Text(
                                cIdx < rows[rIdx].length
                                    ? '${rows[rIdx][cIdx] ?? ''}'
                                    : '',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                        DataCell(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '编辑行',
                                iconSize: 16,
                                visualDensity: VisualDensity.compact,
                                onPressed: widget.busy
                                    ? null
                                    : () => _openRowEditor(
                                          sheetKey: uid,
                                          sheetName: name,
                                          headers: headers,
                                          editRowIndex: rIdx + 1,
                                          existingRow: rows[rIdx],
                                        ),
                                icon: const Icon(Icons.edit_outlined),
                              ),
                              IconButton(
                                tooltip: '删除行',
                                iconSize: 16,
                                visualDensity: VisualDensity.compact,
                                onPressed: widget.busy
                                    ? null
                                    : () => widget.onMutateRow(
                                          uid,
                                          'delete',
                                          rowIndex: rIdx + 1,
                                        ),
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  color: Colors.redAccent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 奶·数据库 II · 高级工具（SQLite 调试控制台 + 实时运行日志）
class MemoryVaultAdvancedToolsPane extends StatefulWidget {
  const MemoryVaultAdvancedToolsPane({
    super.key,
    required this.tokens,
    required this.accentColor,
    required this.runtimeLogs,
    required this.acuSummary,
    required this.busy,
    required this.onRunSql,
    required this.onClearLogs,
  });

  final TavernThemeTokens tokens;
  final Color accentColor;
  final List<Map<String, dynamic>> runtimeLogs;
  final List<Map<String, dynamic>> acuSummary;
  final bool busy;
  final Future<Map<String, dynamic>?> Function(String sql, bool allowWrite)
      onRunSql;
  final VoidCallback onClearLogs;

  @override
  State<MemoryVaultAdvancedToolsPane> createState() =>
      _MemoryVaultAdvancedToolsPaneState();
}

class _MemoryVaultAdvancedToolsPaneState
    extends State<MemoryVaultAdvancedToolsPane> {
  final _sqlCtrl = TextEditingController(
    text: "SELECT name FROM sqlite_master WHERE type='table';",
  );
  bool _allowWrite = false;
  bool _running = false;
  Map<String, dynamic>? _sqlResult;
  String _logFilter = 'all';

  @override
  void dispose() {
    _sqlCtrl.dispose();
    super.dispose();
  }

  Future<void> _execute() async {
    final sql = _sqlCtrl.text.trim();
    if (sql.isEmpty || _running) return;
    setState(() => _running = true);
    try {
      final res = await widget.onRunSql(sql, _allowWrite);
      if (mounted) setState(() => _sqlResult = res);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    final filteredLogs = widget.runtimeLogs.where((l) {
      if (_logFilter == 'all') return true;
      return (l['level'] ?? 'info').toString() == _logFilter;
    }).toList();

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // 1. SQLite 调试控制台
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder.withValues(alpha: 0.4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.terminal_rounded,
                      size: 17, color: widget.accentColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'SQLite 沙箱调试控制台',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '直接查询或调试当前会话的隔离内存 SQLite 表格（默认只读，勾选写入后会按 DDL 校验并回写落库）。',
                style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ActionChip(
                    label: const Text('列出全部表'),
                    onPressed: () => _sqlCtrl.text =
                        "SELECT name FROM sqlite_master WHERE type='table';",
                  ),
                  for (final s in widget.acuSummary.take(4))
                    ActionChip(
                      label: Text('查 ${s['name']}'),
                      onPressed: () =>
                          _sqlCtrl.text = 'SELECT * FROM "${s['sqlTable']}";',
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _sqlCtrl,
                maxLines: 4,
                minLines: 2,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                decoration: const InputDecoration(
                  hintText: '输入 SQLite 语句，如 SELECT * FROM shijie;',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    selected: _allowWrite,
                    label: const Text('允许 INSERT/UPDATE/DELETE 写回'),
                    onSelected: (v) => setState(() => _allowWrite = v),
                  ),
                  FilledButton.icon(
                    onPressed: (_running || widget.busy) ? null : _execute,
                    icon: const Icon(Icons.play_arrow_rounded, size: 16),
                    label: Text(_running ? '执行中…' : '执行 SQL'),
                  ),
                ],
              ),
              if (_sqlResult != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.24),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SelectableText(
                    const JsonEncoder.withIndent('  ').convert({
                      'ok': _sqlResult!['ok'],
                      'executed': _sqlResult!['executed'],
                      'failed': _sqlResult!['failed'],
                      'changedTables': _sqlResult!['changedTables'],
                      if ((_sqlResult!['errors'] as List?)?.isNotEmpty == true)
                        'errors': _sqlResult!['errors'],
                      if ((_sqlResult!['selectResults'] as List?)?.isNotEmpty ==
                          true)
                        'selectResults': _sqlResult!['selectResults'],
                    }),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. 实时运行日志面板
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder.withValues(alpha: 0.4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(Icons.receipt_long_rounded,
                      size: 17, color: widget.accentColor),
                  Text(
                    '运行日志 (${widget.runtimeLogs.length})',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  for (final lv in const ['all', 'info', 'warn', 'error'])
                    ChoiceChip(
                      selected: _logFilter == lv,
                      label: Text(
                        lv == 'all' ? '全部' : lv.toUpperCase(),
                        style: const TextStyle(fontSize: 11),
                      ),
                      onSelected: (_) => setState(() => _logFilter = lv),
                    ),
                  OutlinedButton.icon(
                    onPressed: widget.runtimeLogs.isEmpty
                        ? null
                        : () {
                            final text = filteredLogs
                                .map((l) =>
                                    '[${l['ts']}] [${l['level']}] [${l['stage']}] ${l['message']}')
                                .join('\n');
                            Clipboard.setData(ClipboardData(text: text));
                          },
                    icon: const Icon(Icons.copy_rounded, size: 14),
                    label: const Text('复制'),
                  ),
                  TextButton.icon(
                    onPressed: widget.busy || widget.runtimeLogs.isEmpty
                        ? null
                        : widget.onClearLogs,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 15),
                    label: const Text('清空'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (filteredLogs.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    '当前筛选条件下暂无日志记录。',
                    style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                  ),
                )
              else
                for (final log in filteredLogs.take(50))
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: tokens.isDark
                          ? Colors.black.withValues(alpha: 0.22)
                          : tokens.primaryText.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: tokens.glassBorder.withValues(alpha: 0.28),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: _levelColor((log['level'] ?? 'info').toString())
                                .withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            (log['level'] ?? 'info').toString().toUpperCase(),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color:
                                  _levelColor((log['level'] ?? 'info').toString()),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (log['message'] ?? '').toString(),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: tokens.primaryText,
                                  height: 1.35,
                                ),
                              ),
                              Text(
                                '${log['stage'] ?? 'system'} · ${(log['ts'] ?? '').toString().replaceFirst('T', ' ').split('.').first}',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Color _levelColor(String lv) {
    final isDark = widget.tokens.isDark;
    switch (lv) {
      case 'error':
        return isDark ? Colors.redAccent : const Color(0xFFDC2626);
      case 'warn':
        return isDark ? Colors.amberAccent : const Color(0xFFB45309);
      default:
        return isDark ? Colors.tealAccent : const Color(0xFF0F766E);
    }
  }
}
