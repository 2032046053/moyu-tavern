import 'package:flutter/material.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/worldbook_package.dart';

typedef WorldbookSimulateCallback = Future<WorldbookSimulationResult> Function({
  required String scanText,
  required String bookLoadMode,
  required int maxRecursionDepth,
  required int tokenBudget,
});

/// 弹出响应式世界书触发模拟器弹窗（Android / Web / Windows 桌面端通用）
Future<void> showWorldbookSimulatorDialog(
  BuildContext context, {
  required WorldbookPackageModel book,
  required WorldbookSimulateCallback onSimulate,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _WorldbookSimulatorDialog(
      book: book,
      onSimulate: onSimulate,
    ),
  );
}

class _WorldbookSimulatorDialog extends StatefulWidget {
  const _WorldbookSimulatorDialog({
    required this.book,
    required this.onSimulate,
  });

  final WorldbookPackageModel book;
  final WorldbookSimulateCallback onSimulate;

  @override
  State<_WorldbookSimulatorDialog> createState() =>
      _WorldbookSimulatorDialogState();
}

class _WorldbookSimulatorDialogState extends State<_WorldbookSimulatorDialog> {
  late final TextEditingController _scanController;
  String _loadMode = 'hybrid';
  int _recursionDepth = 2;
  bool _running = false;
  WorldbookSimulationResult? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    final sampleKeywords = widget.book.entries
        .where((e) => !e.isConstant && e.keywords.trim().isNotEmpty)
        .take(2)
        .map((e) => e.keywords.replaceAll('，', ',').split(',').first.trim())
        .where((k) => k.isNotEmpty)
        .join(' ');
    _scanController = TextEditingController(
      text: sampleKeywords.isNotEmpty ? '我们去聊聊关于 $sampleKeywords 的事情吧' : '',
    );
  }

  @override
  void dispose() {
    _scanController.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final res = await widget.onSimulate(
        scanText: _scanController.text.trim(),
        bookLoadMode: _loadMode,
        maxRecursionDepth: _recursionDepth,
        tokenBudget: 16384,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _running = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '模拟运行失败：$e';
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.book.accentColor;
    final res = _result;

    return AlertDialog(
      key: const Key('worldbook_simulator_dialog'),
      backgroundColor: tokens.surfaceElevated,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      title: Row(
        children: [
          Icon(Icons.science_rounded, color: accent, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '触发模拟 · ${widget.book.title}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.close_rounded, color: tokens.secondaryText, size: 19),
            tooltip: '关闭',
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('worldbook_sim_input'),
                controller: _scanController,
                minLines: 2,
                maxLines: 4,
                style: TextStyle(fontSize: 13.2, color: tokens.primaryText),
                decoration: InputDecoration(
                  labelText: '示例对话 / 扫描文本',
                  hintText: '输入几句玩家或角色对话，测试哪些词条会被唤醒…',
                  labelStyle: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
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
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<String>(
                    value: _loadMode,
                    isDense: true,
                    dropdownColor: tokens.surfaceElevated,
                    style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
                    items: const [
                      DropdownMenuItem(value: 'hybrid', child: Text('混合（蓝灯常驻+绿灯触发）')),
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
                    style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
                    items: const [
                      DropdownMenuItem(value: 0, child: Text('不递归 (R0)')),
                      DropdownMenuItem(value: 1, child: Text('递归 1 层')),
                      DropdownMenuItem(value: 2, child: Text('递归 2 层')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _recursionDepth = v);
                    },
                  ),
                  FilledButton.icon(
                    key: const Key('worldbook_sim_run_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    ),
                    onPressed: _running ? null : _run,
                    icon: _running
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.play_arrow_rounded, size: 17),
                    label: Text(_running ? '模拟中…' : '运行模拟'),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12.5)),
              ],
              if (res != null) ...[
                const SizedBox(height: 12),
                Container(
                  key: const Key('worldbook_sim_summary'),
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
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          minHeight: 6,
                          value: res.tokenBudget > 0
                              ? (res.estimatedTokens / res.tokenBudget).clamp(0.0, 1.0)
                              : 0.0,
                          backgroundColor: tokens.primaryText.withOpacityCompat(0.08),
                          valueColor: AlwaysStoppedAnimation<Color>(accent),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                if (res.matchedEntries.isEmpty)
                  Text(
                    '未命中任何词条，请尝试输入词条关键词或切换为混合模式。',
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
                                '${e.isStatic ? "常驻" : "R${e.recursionDepth}·${e.matchedKeyword}"} · ${e.tokens} tok',
                                style: TextStyle(
                                  fontSize: 11.2,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            e.excerpt,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                              height: 1.38,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (res.skippedEntries.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '被预算跳过 ${res.skippedEntries.length} 条：${res.skippedEntries.map((s) => "${s.title}(${s.reason})").join("、")}',
                    style: TextStyle(fontSize: 11.8, color: Colors.orangeAccent.shade200),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
