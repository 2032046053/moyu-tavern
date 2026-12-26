import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/worldbook_package.dart';
import '../worldbook_controller.dart';
import 'worldbook_simulator_dialog.dart';

typedef WorldbookDiagnoseCallback = Future<WorldbookDiagnosticReport> Function({
  required String scanText,
  required String bookLoadMode,
  required int tokenBudget,
  required int scanDepth,
  required bool recursive,
  required int maxRecursionDepth,
});

/// 弹出响应式「世界书健康体检与触发模拟」工作台弹窗
Future<void> showWorldbookDiagnosticsDialog(
  BuildContext context, {
  required WorldbookPackageModel book,
  String? chatId,
  String? initialScanText,
  String? initialLoadMode,
  int? initialTokenBudget,
  int? initialScanDepth,
  bool? initialRecursive,
  List<WorldbookEntryModel>? entriesOverride,
  int initialTabIndex = 0,
  void Function(String entryId)? onEditEntry,
  WorldbookDiagnoseCallback? onDiagnoseOverride,
  WorldbookSimulateCallback? onSimulateOverride,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => WorldbookDiagnosticsDialog(
      book: book,
      chatId: chatId,
      initialScanText: initialScanText,
      initialLoadMode: initialLoadMode,
      initialTokenBudget: initialTokenBudget,
      initialScanDepth: initialScanDepth,
      initialRecursive: initialRecursive,
      entriesOverride: entriesOverride,
      initialTabIndex: initialTabIndex,
      onEditEntry: onEditEntry,
      onDiagnoseOverride: onDiagnoseOverride,
      onSimulateOverride: onSimulateOverride,
    ),
  );
}

class WorldbookDiagnosticsDialog extends ConsumerStatefulWidget {
  const WorldbookDiagnosticsDialog({
    super.key,
    required this.book,
    this.chatId,
    this.initialScanText,
    this.initialLoadMode,
    this.initialTokenBudget,
    this.initialScanDepth,
    this.initialRecursive,
    this.entriesOverride,
    this.initialTabIndex = 0,
    this.onEditEntry,
    this.onDiagnoseOverride,
    this.onSimulateOverride,
  });

  final WorldbookPackageModel book;
  final String? chatId;
  final String? initialScanText;
  final String? initialLoadMode;
  final int? initialTokenBudget;
  final int? initialScanDepth;
  final bool? initialRecursive;
  final List<WorldbookEntryModel>? entriesOverride;
  final int initialTabIndex;
  final void Function(String entryId)? onEditEntry;
  final WorldbookDiagnoseCallback? onDiagnoseOverride;
  final WorldbookSimulateCallback? onSimulateOverride;

  @override
  ConsumerState<WorldbookDiagnosticsDialog> createState() =>
      _WorldbookDiagnosticsDialogState();
}

class _WorldbookDiagnosticsDialogState
    extends ConsumerState<WorldbookDiagnosticsDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late final TextEditingController _scanController;
  late String _loadMode;
  late int _tokenBudget;
  late int _scanDepth;
  late bool _recursive;
  int _recursionDepth = 3;

  bool _diagnosing = false;
  WorldbookDiagnosticReport? _report;
  String? _diagError;

  bool _simulating = false;
  WorldbookSimulationResult? _simResult;
  String? _simError;

  static const List<int> _budgetPresets = [0, 2048, 4096, 8192, 16384, 32768];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    _loadMode = widget.initialLoadMode ?? 'hybrid';
    _tokenBudget = widget.initialTokenBudget ?? 16384;
    _scanDepth = widget.initialScanDepth ?? 8;
    _recursive = widget.initialRecursive ?? true;

    final entries = widget.entriesOverride ?? widget.book.entries;
    final sampleKeywords = entries
        .where((e) => e.enabled && !e.isConstant && e.keywords.trim().isNotEmpty)
        .take(3)
        .map((e) => e.keywords.replaceAll('，', ',').split(',').first.trim())
        .where((k) =>
            k.isNotEmpty &&
            k != '常驻' &&
            k != '常驻设定' &&
            k != '常驻激活')
        .join(' ');
    final seedText = (widget.initialScanText ?? '').trim().isNotEmpty
        ? widget.initialScanText!.trim()
        : (sampleKeywords.isNotEmpty
            ? '我们聊聊关于 $sampleKeywords 的事情吧'
            : '');
    _scanController = TextEditingController(text: seedText);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _runDiagnose();
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _scanController.dispose();
    super.dispose();
  }

  List<int> get _budgetOptions {
    if (_budgetPresets.contains(_tokenBudget)) return _budgetPresets;
    final list = [..._budgetPresets, _tokenBudget]..sort();
    return list;
  }

  String _formatBudget(int tokens) {
    if (tokens <= 0) return '不限额 (0)';
    return '$tokens tok';
  }

  String _modeLabel(String mode) {
    switch (mode) {
      case 'constant':
        return '静态区常驻';
      case 'selective':
        return '仅关键词触发';
      default:
        return '按词条规则';
    }
  }

  Future<void> _runDiagnose() async {
    setState(() {
      _diagnosing = true;
      _diagError = null;
    });
    try {
      final WorldbookDiagnosticReport report;
      if (widget.onDiagnoseOverride != null) {
        report = await widget.onDiagnoseOverride!(
          scanText: '',
          bookLoadMode: _loadMode,
          tokenBudget: _tokenBudget,
          scanDepth: _scanDepth,
          recursive: _recursive,
          maxRecursionDepth: _recursionDepth,
        );
      } else {
        report = await ref
            .read(worldbookLibraryProvider.notifier)
            .diagnoseWorldbook(
              widget.book,
              chatId: widget.chatId,
              scanText: '',
              bookLoadMode: _loadMode,
              tokenBudget: _tokenBudget,
              scanDepth: _scanDepth,
              recursive: _recursive,
              maxRecursionDepth: _recursionDepth,
              entriesOverride: widget.entriesOverride,
            );
      }
      if (!mounted) return;
      setState(() {
        _report = report;
        _diagnosing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _diagError = '体检检测失败：$e';
        _diagnosing = false;
      });
    }
  }

  Future<void> _runSimulation() async {
    setState(() {
      _simulating = true;
      _simError = null;
    });
    try {
      final WorldbookSimulationResult res;
      if (widget.onSimulateOverride != null) {
        res = await widget.onSimulateOverride!(
          scanText: _scanController.text.trim(),
          bookLoadMode: _loadMode,
          maxRecursionDepth: _recursionDepth,
          tokenBudget: _tokenBudget,
        );
      } else {
        res = await ref
            .read(worldbookLibraryProvider.notifier)
            .simulateWorldbook(
              widget.book,
              scanText: _scanController.text.trim(),
              bookLoadMode: _loadMode,
              maxRecursionDepth: _recursionDepth,
              tokenBudget: _tokenBudget,
              entriesOverride: widget.entriesOverride,
            );
      }
      if (!mounted) return;
      setState(() {
        _simResult = res;
        _simulating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _simError = '触发模拟失败：$e';
        _simulating = false;
      });
    }
  }

  void _jumpToEditEntry(String entryId) {
    final cb = widget.onEditEntry;
    if (cb == null || entryId.isEmpty) return;
    Navigator.of(context).pop();
    cb(entryId);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.book.accentColor;
    final screen = MediaQuery.sizeOf(context);
    final isCompact = screen.width < 600;
    final dialogMaxWidth = isCompact
        ? (screen.width - 16).clamp(280.0, 580.0)
        : math.min(780.0, screen.width - 56);
    final dialogMaxHeight = math.min(760.0, screen.height - (isCompact ? 28 : 48));

    return Dialog(
      key: const Key('worldbook_diagnostics_dialog'),
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: isCompact ? 8 : 28,
        vertical: isCompact ? 14 : 24,
      ),
      child: SizedBox(
        width: dialogMaxWidth,
        height: dialogMaxHeight,
        child: Container(
          decoration: BoxDecoration(
            color: tokens.surfaceElevated.withOpacityCompat(0.97),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: tokens.isDark
                  ? Colors.white.withOpacityCompat(0.12)
                  : tokens.glassBorder,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacityCompat(
                  tokens.isDark ? 0.48 : 0.18,
                ),
                blurRadius: 30,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部标题栏
              Padding(
                padding: EdgeInsets.fromLTRB(
                  isCompact ? 14 : 20,
                  14,
                  isCompact ? 8 : 14,
                  6,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: accent.withOpacityCompat(0.16),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.health_and_safety_rounded,
                        color: accent,
                        size: 19,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '世界书体检检测 | ${widget.book.title}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isCompact ? 14.5 : 16.0,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          if (widget.entriesOverride != null)
                            Text(
                              '正在检测当前编辑器草稿（${widget.entriesOverride!.length} 条词条）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.4,
                                color: accent,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          else if (widget.chatId != null &&
                              widget.chatId!.isNotEmpty)
                            Text(
                              '已关联当前会话，同步实况检测上下文命中与预算',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.4,
                                color: tokens.secondaryText,
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.secondaryText,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),

              // 分页标签栏
              Container(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: tokens.glassBorder),
                  ),
                ),
                child: TabBar(
                  controller: _tabController,
                  indicatorColor: accent,
                  labelColor: accent,
                  unselectedLabelColor: tokens.secondaryText,
                  labelStyle: const TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w700,
                  ),
                  tabs: const [
                    Tab(
                      key: Key('worldbook_diag_tab_health'),
                      text: '健康体检与加载检测',
                    ),
                    Tab(
                      key: Key('worldbook_diag_tab_sim'),
                      text: '关键词触发模拟',
                    ),
                  ],
                ),
              ),

              // 标签内容区
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildHealthTab(tokens, accent, isCompact),
                    _buildSimulatorTab(tokens, accent, isCompact),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHealthTab(
    TavernThemeTokens tokens,
    Color accent,
    bool isCompact,
  ) {
    final report = _report;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 12 : 20,
        12,
        isCompact ? 12 : 20,
        18,
      ),
      children: [
        // 检测参数栏
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.primaryText.withOpacityCompat(0.04),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '模式',
                    style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                  ),
                  const SizedBox(width: 6),
                  DropdownButton<String>(
                    value: _loadMode,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    dropdownColor: tokens.surfaceElevated,
                    style: TextStyle(fontSize: 12.4, color: tokens.primaryText),
                    items: const [
                      DropdownMenuItem(value: 'hybrid', child: Text('按词条规则')),
                      DropdownMenuItem(value: 'constant', child: Text('静态区常驻')),
                      DropdownMenuItem(value: 'selective', child: Text('仅关键词触发')),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => _loadMode = v);
                      _runDiagnose();
                    },
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '预算',
                    style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                  ),
                  const SizedBox(width: 6),
                  DropdownButton<int>(
                    value: _tokenBudget,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    dropdownColor: tokens.surfaceElevated,
                    style: TextStyle(fontSize: 12.4, color: tokens.primaryText),
                    items: _budgetOptions
                        .map(
                          (b) => DropdownMenuItem<int>(
                            value: b,
                            child: Text(_formatBudget(b)),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => _tokenBudget = v);
                      _runDiagnose();
                    },
                  ),
                ],
              ),
              FilledButton.icon(
                key: const Key('worldbook_diag_rerun_btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                ),
                onPressed: _diagnosing ? null : _runDiagnose,
                icon: _diagnosing
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 15),
                label: Text(
                  _diagnosing ? '检测中…' : '重新检测',
                  style: const TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        if (_diagnosing && report == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 42),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(strokeWidth: 2.4, color: accent),
                const SizedBox(height: 12),
                Text(
                  '正在体检词条正文、关键词正则、预算与递归规则…',
                  style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
                ),
              ],
            ),
          )
        else if (_diagError != null)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.redAccent.withOpacityCompat(0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.redAccent.withOpacityCompat(0.4)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline_rounded, color: Colors.redAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _diagError!,
                    style: const TextStyle(fontSize: 12.6, color: Colors.redAccent),
                  ),
                ),
              ],
            ),
          )
        else if (report != null) ...[
          _buildScoreSummaryCard(tokens, report),
          if (report.liveCheck != null) ...[
            const SizedBox(height: 12),
            _buildLiveCheckCard(tokens, accent, report),
          ],
          const SizedBox(height: 14),
          _buildIssuesSection(tokens, accent, report),
          if (report.topHeavyEntries.isNotEmpty) ...[
            const SizedBox(height: 14),
            _buildHeavyEntriesSection(tokens, accent, report),
          ],
        ],
      ],
    );
  }

  Widget _buildScoreSummaryCard(
    TavernThemeTokens tokens,
    WorldbookDiagnosticReport report,
  ) {
    final Color statusColor;
    final String statusText;
    final IconData statusIcon;
    if (report.status == 'error') {
      statusColor = Colors.redAccent;
      statusText = '发现 ${report.errorCount} 项阻断问题';
      statusIcon = Icons.error_rounded;
    } else if (report.status == 'warning') {
      statusColor = Colors.amber.shade700;
      statusText = '存在 ${report.warningCount} 项加载预警';
      statusIcon = Icons.warning_amber_rounded;
    } else {
      statusColor = const Color(0xFF10B981);
      statusText = '词条结构与加载预算健康';
      statusIcon = Icons.verified_rounded;
    }

    final budgetLabel =
        report.tokenBudget <= 0 ? '不限额' : '${report.tokenBudget} tok';

    return Container(
      key: const Key('worldbook_diag_score_card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: statusColor.withOpacityCompat(tokens.isDark ? 0.13 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: statusColor.withOpacityCompat(0.38)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                decoration: BoxDecoration(
                  color: statusColor,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${report.score} 分',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(statusIcon, size: 18, color: statusColor),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _metricChip(
                tokens,
                '词条 ${report.totalEntries} (启用 ${report.enabledEntries} | 停用 ${report.disabledEntries})',
              ),
              _metricChip(
                tokens,
                '常驻 ${report.staticCount} 条 (~${report.staticTokens} tok)',
              ),
              _metricChip(
                tokens,
                '触发 ${report.dynamicCount} 条 (~${report.dynamicTokens} tok)',
              ),
              _metricChip(
                tokens,
                '最大单条 ~${report.maxSingleEntryTokens} tok | 预算 $budgetLabel',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metricChip(TavernThemeTokens tokens, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated.withOpacityCompat(0.85),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.6,
          fontWeight: FontWeight.w600,
          color: tokens.primaryText,
        ),
      ),
    );
  }

  Widget _buildLiveCheckCard(
    TavernThemeTokens tokens,
    Color accent,
    WorldbookDiagnosticReport report,
  ) {
    final live = report.liveCheck!;
    return Container(
      key: const Key('worldbook_diag_live_card'),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: accent.withOpacityCompat(tokens.isDark ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withOpacityCompat(0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.radar_rounded, size: 17, color: accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '当前会话实况加载检测',
                  style: TextStyle(
                    fontSize: 13.4,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              Text(
                '命中 ${live.matchedEntries.length} | 跳过 ${live.skippedEntries.length} | ~${live.estimatedTokens} tok',
                style: TextStyle(
                  fontSize: 11.4,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            '参数：${_modeLabel(report.bookLoadMode)} | 扫描最近 ${report.scanDepth} 条 | 递归 ${report.recursive ? "开" : "关"} | 预算 ${_formatBudget(report.tokenBudget)}',
            style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
          ),
          if (live.matchedEntries.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: live.matchedEntries.take(16).map((m) {
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: (m.isStatic
                            ? const Color(0xFF3B82F6)
                            : const Color(0xFF10B981))
                        .withOpacityCompat(0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${m.title} (${m.isStatic ? "常驻" : "R${m.recursionDepth} ${m.matchedKeyword}"} | ${m.tokens} tok)',
                    style: TextStyle(
                      fontSize: 11.3,
                      fontWeight: FontWeight.w600,
                      color: tokens.primaryText,
                    ),
                  ),
                );
              }).toList(),
            ),
          ] else ...[
            const SizedBox(height: 6),
            Text(
              '当前最近对话暂未命中任何词条（若希望部分设定每轮稳定生效，请将其设为常驻）。',
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
          ],
          if (live.skippedEntries.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.orangeAccent.withOpacityCompat(0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.orangeAccent.withOpacityCompat(0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '以下 ${live.skippedEntries.length} 条已命中但被跳过（请调大预算或开启无视限额）：',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.orangeAccent,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ...live.skippedEntries.map(
                    (s) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '• ${s.title} (~${s.tokens} tok | 原因: ${s.reason})',
                              style: TextStyle(
                                fontSize: 11.8,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          if (widget.onEditEntry != null && s.id.isNotEmpty)
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                              ),
                              onPressed: () => _jumpToEditEntry(s.id),
                              child: const Text('去编辑'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildIssuesSection(
    TavernThemeTokens tokens,
    Color accent,
    WorldbookDiagnosticReport report,
  ) {
    return Column(
      key: const Key('worldbook_diag_issues_section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '规则与加载诊断清单 (${report.issues.length})',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.secondaryText,
          ),
        ),
        const SizedBox(height: 8),
        if (report.issues.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF10B981).withOpacityCompat(0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: const Color(0xFF10B981).withOpacityCompat(0.35),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF10B981),
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '未发现阻断或预警问题：词条正文、触发关键词、正则表达式、递归关系与预算均处于健康状态。',
                    style: TextStyle(
                      fontSize: 12.6,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          ...report.issues.map((issue) {
            final Color color;
            final String badge;
            final IconData icon;
            if (issue.isError) {
              color = Colors.redAccent;
              badge = '错误';
              icon = Icons.error_rounded;
            } else if (issue.isWarning) {
              color = Colors.amber.shade700;
              badge = '预警';
              icon = Icons.warning_amber_rounded;
            } else {
              color = const Color(0xFF3B82F6);
              badge = '提示';
              icon = Icons.info_outline_rounded;
            }
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: tokens.primaryText.withOpacityCompat(0.035),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: color.withOpacityCompat(0.36)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(icon, size: 17, color: color),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          issue.title,
                          style: TextStyle(
                            fontSize: 13.0,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: color.withOpacityCompat(0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            fontSize: 10.8,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (issue.detail.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      issue.detail,
                      style: TextStyle(
                        fontSize: 12.1,
                        height: 1.42,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                  if (issue.suggestion.isNotEmpty ||
                      (issue.entryId.isNotEmpty &&
                          widget.onEditEntry != null)) ...[
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (issue.suggestion.isNotEmpty)
                          Expanded(
                            child: Text(
                              '修复建议：${issue.suggestion}',
                              style: TextStyle(
                                fontSize: 11.8,
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                          ),
                        if (issue.entryId.isNotEmpty &&
                            widget.onEditEntry != null)
                          TextButton.icon(
                            key: Key('worldbook_diag_fix_${issue.entryId}'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              foregroundColor: accent,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            onPressed: () => _jumpToEditEntry(issue.entryId),
                            icon: const Icon(Icons.edit_rounded, size: 14),
                            label: const Text(
                              '去编辑',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _buildHeavyEntriesSection(
    TavernThemeTokens tokens,
    Color accent,
    WorldbookDiagnosticReport report,
  ) {
    final maxTok = report.topHeavyEntries.fold<int>(
      1,
      (prev, e) => math.max(prev, e.tokens),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '大词条体量分布（Top ${report.topHeavyEntries.length}）',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.secondaryText,
          ),
        ),
        const SizedBox(height: 8),
        ...report.topHeavyEntries.map((item) {
          final ratio = (item.tokens / maxTok).clamp(0.05, 1.0);
          final barColor = item.exceedsBudget
              ? Colors.redAccent
              : (item.isStatic ? const Color(0xFF3B82F6) : accent);
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
            decoration: BoxDecoration(
              color: tokens.primaryText.withOpacityCompat(0.035),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: item.exceedsBudget
                    ? Colors.redAccent.withOpacityCompat(0.45)
                    : tokens.glassBorder,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                          color: item.enabled
                              ? tokens.primaryText
                              : tokens.secondaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (item.exceedsBudget)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withOpacityCompat(0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '超预算',
                          style: TextStyle(
                            fontSize: 10.4,
                            fontWeight: FontWeight.w700,
                            color: Colors.redAccent,
                          ),
                        ),
                      ),
                    if (item.ignoreBudget)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981).withOpacityCompat(0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '无视限额',
                          style: TextStyle(
                            fontSize: 10.4,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF10B981),
                          ),
                        ),
                      ),
                    Text(
                      '~${item.tokens} tok | ${item.chars} 字',
                      style: TextStyle(
                        fontSize: 11.4,
                        fontWeight: FontWeight.w600,
                        color: barColor,
                      ),
                    ),
                    if (widget.onEditEntry != null && item.id.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: '编辑该词条',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 26,
                          minHeight: 26,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => _jumpToEditEntry(item.id),
                        icon: Icon(
                          Icons.edit_outlined,
                          size: 15,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 5,
                    value: ratio,
                    backgroundColor: tokens.primaryText.withOpacityCompat(0.08),
                    valueColor: AlwaysStoppedAnimation<Color>(barColor),
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildSimulatorTab(
    TavernThemeTokens tokens,
    Color accent,
    bool isCompact,
  ) {
    final res = _simResult;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 12 : 20,
        12,
        isCompact ? 12 : 20,
        18,
      ),
      children: [
        TextField(
          key: const Key('worldbook_diag_sim_input'),
          controller: _scanController,
          minLines: 2,
          maxLines: 5,
          style: TextStyle(fontSize: 13.0, color: tokens.primaryText),
          decoration: InputDecoration(
            labelText: '测试对话 / 扫描文本',
            hintText: '输入玩家或角色台词，实测哪些蓝灯常驻 / 绿灯关键词 / 递归词条会被唤醒…',
            labelStyle: TextStyle(fontSize: 12.4, color: tokens.secondaryText),
            filled: true,
            fillColor: tokens.primaryText.withOpacityCompat(0.045),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: tokens.glassBorder),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: tokens.glassBorder),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<String>(
              value: _loadMode,
              isDense: true,
              dropdownColor: tokens.surfaceElevated,
              style: TextStyle(fontSize: 12.4, color: tokens.primaryText),
              items: const [
                DropdownMenuItem(value: 'hybrid', child: Text('按词条规则')),
                DropdownMenuItem(value: 'selective', child: Text('纯关键词触发')),
                DropdownMenuItem(value: 'constant', child: Text('全书常驻')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _loadMode = v);
              },
            ),
            DropdownButton<int>(
              value: _recursionDepth,
              isDense: true,
              dropdownColor: tokens.surfaceElevated,
              style: TextStyle(fontSize: 12.4, color: tokens.primaryText),
              items: const [
                DropdownMenuItem(value: 0, child: Text('不递归 (R0)')),
                DropdownMenuItem(value: 1, child: Text('递归 1 层')),
                DropdownMenuItem(value: 2, child: Text('递归 2 层')),
                DropdownMenuItem(value: 3, child: Text('递归 3 层')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _recursionDepth = v);
              },
            ),
            DropdownButton<int>(
              value: _tokenBudget,
              isDense: true,
              dropdownColor: tokens.surfaceElevated,
              style: TextStyle(fontSize: 12.4, color: tokens.primaryText),
              items: _budgetOptions
                  .map(
                    (b) => DropdownMenuItem<int>(
                      value: b,
                      child: Text('预算 ${_formatBudget(b)}'),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _tokenBudget = v);
              },
            ),
            FilledButton.icon(
              key: const Key('worldbook_diag_sim_run_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              ),
              onPressed: _simulating ? null : _runSimulation,
              icon: _simulating
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.play_arrow_rounded, size: 17),
              label: Text(_simulating ? '模拟中…' : '运行触发模拟'),
            ),
          ],
        ),
        if (_simError != null) ...[
          const SizedBox(height: 10),
          Text(
            _simError!,
            style: const TextStyle(color: Colors.redAccent, fontSize: 12.4),
          ),
        ],
        if (res != null) ...[
          const SizedBox(height: 12),
          Container(
            key: const Key('worldbook_diag_sim_summary'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: accent.withOpacityCompat(tokens.isDark ? 0.14 : 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: accent.withOpacityCompat(0.32)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  res.tokenBudget > 0
                      ? '命中 ${res.matchedEntries.length} / ${res.totalEntries} 条（常驻 ${res.staticCount} | 动态 ${res.dynamicCount}）| 约 ${res.estimatedTokens} / ${res.tokenBudget} tok'
                      : '命中 ${res.matchedEntries.length} / ${res.totalEntries} 条（常驻 ${res.staticCount} | 动态 ${res.dynamicCount}）| 约 ${res.estimatedTokens} tok（不限额）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                if (res.tokenBudget > 0) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: (res.estimatedTokens / res.tokenBudget)
                          .clamp(0.0, 1.0),
                      backgroundColor:
                          tokens.primaryText.withOpacityCompat(0.08),
                      valueColor: AlwaysStoppedAnimation<Color>(accent),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (res.matchedEntries.isEmpty)
            Text(
              '未命中任何词条，请尝试在上方输入词条关键词或切换为「按词条规则」模式。',
              style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
            )
          else
            ...res.matchedEntries.map(
              (e) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: tokens.primaryText.withOpacityCompat(0.04),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.glassBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            e.title,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        Text(
                          '${e.isStatic ? "常驻" : "R${e.recursionDepth} 命中: ${e.matchedKeyword}"} | ${e.tokens} tok',
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                        if (widget.onEditEntry != null && e.id.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: '编辑词条',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: () => _jumpToEditEntry(e.id),
                            icon: Icon(
                              Icons.edit_outlined,
                              size: 15,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      e.excerpt,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.secondaryText,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (res.skippedEntries.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.orangeAccent.withOpacityCompat(0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.orangeAccent.withOpacityCompat(0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '被跳过 ${res.skippedEntries.length} 条：',
                    style: const TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w700,
                      color: Colors.orangeAccent,
                    ),
                  ),
                  const SizedBox(height: 4),
                  ...res.skippedEntries.map(
                    (s) => Text(
                      '• ${s.title} (~${s.tokens} tok | ${s.reason})',
                      style: TextStyle(
                        fontSize: 11.8,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }
}
