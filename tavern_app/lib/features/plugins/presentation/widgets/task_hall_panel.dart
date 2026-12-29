import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../arcadia/presentation/widgets/arcadia_task_hall_bridge_dialog.dart';

/// 任务大厅单条任务模型（统一兼容任务规则 rule 与详细任务 detail）
@immutable
class TaskHallItem {
  const TaskHallItem({
    required this.id,
    required this.title,
    required this.category,
    required this.kind,
    required this.content,
    this.preview = '',
    this.detailMeta = const <String, dynamic>{},
    this.updatedAt = '',
  });

  final String id;
  final String title;
  final String category;
  final String kind; // 'rule' | 'detail'
  final String content;
  final String preview;
  final Map<String, dynamic> detailMeta;
  final String updatedAt;

  bool get isDetail => kind == 'detail';

  factory TaskHallItem.fromJson(Map<String, dynamic> j) {
    final rawMeta = j['detailMeta'];
    return TaskHallItem(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      category: (j['category'] ?? '其他任务').toString(),
      kind: (j['kind'] ?? 'rule').toString(),
      content: (j['content'] ?? '').toString(),
      preview: (j['preview'] ?? '').toString(),
      detailMeta:
          rawMeta is Map ? Map<String, dynamic>.from(rawMeta) : const {},
      updatedAt: (j['updatedAt'] ?? '').toString(),
    );
  }
}

@immutable
class TaskHallCategory {
  const TaskHallCategory({required this.name, required this.count});

  final String name;
  final int count;

  factory TaskHallCategory.fromJson(Map<String, dynamic> j) {
    return TaskHallCategory(
      name: (j['name'] ?? '').toString(),
      count: (j['count'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class TaskHallBundle {
  const TaskHallBundle({
    required this.sourceUrl,
    required this.ruleCount,
    required this.detailCount,
    required this.categories,
    required this.tasks,
    this.stale = false,
    this.warning = '',
  });

  final String sourceUrl;
  final int ruleCount;
  final int detailCount;
  final List<TaskHallCategory> categories;
  final List<TaskHallItem> tasks;
  final bool stale;
  final String warning;

  factory TaskHallBundle.fromJson(Map<String, dynamic> j) {
    final rawCats = j['categories'] as List<dynamic>? ?? const [];
    final rawTasks = j['tasks'] as List<dynamic>? ?? const [];
    return TaskHallBundle(
      sourceUrl:
          (j['sourceUrl'] ?? 'https://renwu.momoaisite.com').toString(),
      ruleCount: (j['ruleCount'] as num?)?.toInt() ?? 0,
      detailCount: (j['detailCount'] as num?)?.toInt() ?? 0,
      categories: rawCats
          .whereType<Map>()
          .map((e) => TaskHallCategory.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      tasks: rawTasks
          .whereType<Map>()
          .map((e) => TaskHallItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      stale: j['stale'] == true,
      warning: (j['warning'] ?? '').toString(),
    );
  }
}

typedef TaskHallLoader = Future<TaskHallBundle> Function({
  required String kind,
  required bool forceRefresh,
});

typedef TaskHallWorldbookImporter = Future<Map<String, dynamic>> Function(
  TaskHallItem item,
  String characterId,
);

/// 状态栏配套「任务大厅」（整合 https://renwu.momoaisite.com/）：
/// - 支持在右侧停靠栏紧凑浏览与宽屏弹窗两种形态；
/// - 支持「任务规则 / 详细任务」双榜切换、14 类分类胶囊筛选与实时关键词搜索；
/// - 支持一键填入当前状态栏任务输入框、一键导入当前角色世界书、与一键复制全文。
class TaskHallPanel extends StatefulWidget {
  const TaskHallPanel({
    super.key,
    required this.characterId,
    required this.accentColor,
    this.compact = true,
    this.hasTargetStatusSandbox = false,
    this.onApplyToStatusSandbox,
    this.onWorldbookImported,
    this.onAcceptedToArcadia,
    this.loaderOverride,
    this.importerOverride,
  });

  final String characterId;
  final Color accentColor;
  final bool compact;
  final bool hasTargetStatusSandbox;
  final ValueChanged<TaskHallItem>? onApplyToStatusSandbox;
  final VoidCallback? onWorldbookImported;
  final VoidCallback? onAcceptedToArcadia;
  final TaskHallLoader? loaderOverride;
  final TaskHallWorldbookImporter? importerOverride;

  @override
  State<TaskHallPanel> createState() => _TaskHallPanelState();
}

class _TaskHallPanelState extends State<TaskHallPanel> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _kind = 'rule'; // 'rule' | 'detail'
  String _selectedCategory = '全部';
  String _query = '';
  bool _loading = true;
  String? _error;
  TaskHallBundle? _bundle;
  final Set<String> _importingIds = <String>{};
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load(forceRefresh: false));
  }

  @override
  void didUpdateWidget(covariant TaskHallPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.characterId != widget.characterId && _importingIds.isNotEmpty) {
      _importingIds.clear();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({required bool forceRefresh}) async {
    final seq = ++_loadSeq;
    final reqKind = _kind;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final TaskHallBundle res;
      if (widget.loaderOverride != null) {
        res = await widget.loaderOverride!(
          kind: reqKind,
          forceRefresh: forceRefresh,
        );
      } else {
        final q =
            '/api/plugins/task-hall/tasks?kind=${Uri.encodeQueryComponent(reqKind)}'
            '${forceRefresh ? '&forceRefresh=true' : ''}';
        final json = await TavernApiClient.instance.getJson(q);
        res = TaskHallBundle.fromJson(json);
      }
      if (!mounted || seq != _loadSeq) return;
      final validCats = res.categories.map((c) => c.name).toSet();
      setState(() {
        _bundle = res;
        if (_selectedCategory != '全部' && !validCats.contains(_selectedCategory)) {
          _selectedCategory = '全部';
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _error = '加载任务大厅失败：$e';
        _loading = false;
      });
    }
  }

  List<TaskHallItem> get _filteredTasks {
    final all = _bundle?.tasks ?? const <TaskHallItem>[];
    final q = _query.trim().toLowerCase();
    return all.where((item) {
      if (_selectedCategory != '全部' && item.category != _selectedCategory) {
        return false;
      }
      if (q.isEmpty) return true;
      return item.title.toLowerCase().contains(q) ||
          item.category.toLowerCase().contains(q) ||
          item.content.toLowerCase().contains(q);
    }).toList();
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(fontSize: 12.5)),
          behavior: SnackBarBehavior.floating,
          backgroundColor: isError ? const Color(0xFFDC2626) : null,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _copyTask(TaskHallItem item) async {
    try {
      await Clipboard.setData(ClipboardData(text: item.content));
    } catch (_) {}
    _showSnack('已复制《${item.title}》到剪贴板');
  }

  Future<void> _applyToStatus(TaskHallItem item) async {
    unawaited(
      Clipboard.setData(ClipboardData(text: item.content)).catchError((_) {}),
    );
    if (widget.onApplyToStatusSandbox != null) {
      widget.onApplyToStatusSandbox!(item);
    } else {
      _showSnack('已复制《${item.title}》，可直接粘贴到状态栏任务补充要求');
    }
  }

  Future<void> _acceptToArcadia(TaskHallItem item) async {
    if (widget.characterId.trim().isEmpty) {
      _showSnack('请先进入一个角色对话后再接取任务到阿卡狄亚终端', isError: true);
      return;
    }
    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => ArcadiaAcceptTaskHallDialog(
        characterId: widget.characterId,
        taskId: item.id,
        title: item.title,
        category: item.category,
        kind: item.kind,
        content: item.content,
        accentColor: widget.accentColor,
      ),
    );
    if (!mounted || res == null) return;
    widget.onAcceptedToArcadia?.call();
    _showSnack('已接取《${item.title}》到阿卡狄亚终端，完成结算将自动修改人物属性！');
  }

  Future<void> _importWorldbook(TaskHallItem item) async {
    if (_importingIds.contains(item.id)) return;
    setState(() => _importingIds.add(item.id));
    try {
      final Map<String, dynamic> res;
      if (widget.importerOverride != null) {
        res = await widget.importerOverride!(item, widget.characterId);
      } else {
        res = await TavernApiClient.instance.postJson(
          '/api/plugins/task-hall/import-worldbook',
          <String, dynamic>{
            'title': item.title,
            'category': item.category,
            'content': item.content,
            'characterId': widget.characterId,
            'worldbookTitle': '任务大厅规则库',
          },
        );
      }
      widget.onWorldbookImported?.call();
      final wbTitle = (res['worldbookTitle'] ?? '任务大厅规则库').toString();
      final bound = res['boundToSession'] == true;
      _showSnack(
        bound
            ? '已导入《${item.title}》至世界书「$wbTitle」并自动绑定当前会话'
            : '已导入《${item.title}》至世界书「$wbTitle」',
      );
    } catch (e) {
      _showSnack('导入世界书失败：$e', isError: true);
    } finally {
      if (mounted) {
        setState(() => _importingIds.remove(item.id));
      }
    }
  }

  void _openDetailDialog(TaskHallItem item) {
    final tokens = context.tavernTokens;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (ctx) {
          return AlertDialog(
            backgroundColor: tokens.isDark
                ? const Color(0xFF171B29)
                : const Color(0xFFFFFFFF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: tokens.glassBorder),
            ),
            titlePadding: const EdgeInsets.fromLTRB(18, 16, 12, 8),
            title: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _TagPill(
                            text: item.isDetail ? '详细任务' : '任务规则',
                            color: widget.accentColor,
                          ),
                          _TagPill(
                            text: item.category,
                            color: tokens.secondaryText,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
            content: Builder(
              builder: (dlgCtx) {
                final sz = MediaQuery.sizeOf(dlgCtx);
                final contentW =
                    math.min(520.0, math.max(220.0, sz.width - 96.0));
                final contentH =
                    math.min(360.0, math.max(160.0, sz.height - 260.0));
                return SizedBox(
                  width: contentW,
                  height: contentH,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.isDark
                          ? Colors.black.withValues(alpha: 0.28)
                          : Colors.black.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: tokens.glassBorder.withValues(alpha: 0.6),
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        item.content,
                        style: TextStyle(
                          fontSize: 12.2,
                          height: 1.5,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            actions: [
              TextButton.icon(
                onPressed: () async {
                  await _copyTask(item);
                },
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('复制全文'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  await _importWorldbook(item);
                },
                icon: const Icon(Icons.menu_book_rounded, size: 15),
                label: const Text('导入世界书'),
              ),
              FilledButton.tonalIcon(
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  await _acceptToArcadia(item);
                },
                icon: const Icon(Icons.explore_outlined, size: 15),
                label: const Text('接取到阿卡狄亚'),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: widget.accentColor,
                ),
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  await _applyToStatus(item);
                },
                icon: const Icon(Icons.bolt_rounded, size: 15),
                label: Text(
                  widget.hasTargetStatusSandbox ? '填入状态栏' : '复制并应用',
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final bundle = _bundle;
    final tasks = _filteredTasks;
    final ruleCount = bundle?.ruleCount ?? 0;
    final detailCount = bundle?.detailCount ?? 0;

    return Column(
      key: const Key('task_hall_panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部双榜切换 + 刷新源站
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.compact ? 10 : 14,
            widget.compact ? 8 : 10,
            widget.compact ? 8 : 12,
            6,
          ),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    color: tokens.isDark
                        ? Colors.white.withValues(alpha: 0.06)
                        : Colors.black.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _KindSwitchBtn(
                          key: const Key('task_hall_kind_rule'),
                          label: '任务规则',
                          count: ruleCount,
                          selected: _kind == 'rule',
                          accentColor: widget.accentColor,
                          onTap: () {
                            if (_kind == 'rule') return;
                            setState(() {
                              _kind = 'rule';
                              _selectedCategory = '全部';
                            });
                            unawaited(_load(forceRefresh: false));
                          },
                        ),
                      ),
                      const SizedBox(width: 3),
                      Expanded(
                        child: _KindSwitchBtn(
                          key: const Key('task_hall_kind_detail'),
                          label: '详细任务',
                          count: detailCount,
                          selected: _kind == 'detail',
                          accentColor: widget.accentColor,
                          onTap: () {
                            if (_kind == 'detail') return;
                            setState(() {
                              _kind = 'detail';
                              _selectedCategory = '全部';
                            });
                            unawaited(_load(forceRefresh: false));
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                key: const Key('task_hall_refresh_btn'),
                tooltip: '强制刷新任务大厅',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                icon: Icon(
                  Icons.sync_rounded,
                  size: 16,
                  color: tokens.secondaryText,
                ),
                onPressed: _loading ? null : () => _load(forceRefresh: true),
              ),
            ],
          ),
        ),

        // 搜索框
        Padding(
          padding: EdgeInsets.symmetric(horizontal: widget.compact ? 10 : 14),
          child: SizedBox(
            height: 34,
            child: TextField(
              key: const Key('task_hall_search_input'),
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              style: TextStyle(fontSize: 12.2, color: tokens.primaryText),
              decoration: InputDecoration(
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                hintText: '搜索任务标题、分类或关键词…',
                hintStyle: TextStyle(
                  fontSize: 11.8,
                  color: tokens.secondaryText.withValues(alpha: 0.7),
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 15,
                  color: tokens.secondaryText,
                ),
                prefixIconConstraints:
                    const BoxConstraints(minWidth: 32, minHeight: 32),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: tokens.secondaryText,
                        ),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      ),
                filled: true,
                fillColor: tokens.isDark
                    ? Colors.white.withValues(alpha: 0.05)
                    : Colors.black.withValues(alpha: 0.04),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: tokens.glassBorder.withValues(alpha: 0.7),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: tokens.glassBorder.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ),
          ),
        ),

        // 分类筛选胶囊条
        if (bundle != null && bundle.categories.isNotEmpty)
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(
                widget.compact ? 10 : 14,
                6,
                widget.compact ? 10 : 14,
                4,
              ),
              children: [
                _CategoryChip(
                  label: '全部 (${bundle.tasks.length})',
                  selected: _selectedCategory == '全部',
                  accentColor: widget.accentColor,
                  onTap: () => setState(() => _selectedCategory = '全部'),
                ),
                ...bundle.categories.map(
                  (c) => _CategoryChip(
                    label: '${c.name} (${c.count})',
                    selected: _selectedCategory == c.name,
                    accentColor: widget.accentColor,
                    onTap: () => setState(() => _selectedCategory = c.name),
                  ),
                ),
              ],
            ),
          ),

        if (bundle != null && bundle.warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
            child: Text(
              bundle.warning,
              style: const TextStyle(fontSize: 11, color: Color(0xFFF59E0B)),
            ),
          ),

        // 主列表区域
        Expanded(
          child: _loading
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: widget.accentColor,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '正在同步任务大厅…',
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                )
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                            const SizedBox(height: 10),
                            FilledButton.tonal(
                              onPressed: () => _load(forceRefresh: true),
                              child: const Text('重试连接'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : tasks.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  (bundle == null || bundle.tasks.isEmpty)
                                      ? '暂未获取到任务列表（源站可能繁忙或离线）'
                                      : '当前筛选条件下暂无匹配任务',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                if (bundle == null || bundle.tasks.isEmpty)
                                  FilledButton.tonal(
                                    onPressed: () => _load(forceRefresh: true),
                                    child: const Text('重试连接'),
                                  )
                                else if (_selectedCategory != '全部' ||
                                    _query.trim().isNotEmpty)
                                  OutlinedButton(
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() {
                                        _selectedCategory = '全部';
                                        _query = '';
                                      });
                                    },
                                    child: const Text('清空筛选'),
                                  ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          key: const Key('task_hall_list'),
                          padding: EdgeInsets.fromLTRB(
                            widget.compact ? 10 : 14,
                            6,
                            widget.compact ? 10 : 14,
                            12,
                          ),
                          itemCount: tasks.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final item = tasks[index];
                            final importing = _importingIds.contains(item.id);
                            return _TaskHallCard(
                              item: item,
                              accentColor: widget.accentColor,
                              importing: importing,
                              hasTargetStatusSandbox:
                                  widget.hasTargetStatusSandbox,
                              onPreview: () => _openDetailDialog(item),
                              onCopy: () => unawaited(_copyTask(item)),
                              onAcceptToArcadia: () =>
                                  unawaited(_acceptToArcadia(item)),
                              onApplyStatus: () =>
                                  unawaited(_applyToStatus(item)),
                              onImportWorldbook: () =>
                                  unawaited(_importWorldbook(item)),
                            );
                          },
                        ),
        ),

        // 底部源站投稿说明条
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: tokens.glassBorder.withValues(alpha: 0.5),
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '源站：renwu.momoaisite.com',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.8,
                    color: tokens.secondaryText.withValues(alpha: 0.78),
                  ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 26),
                ),
                onPressed: () async {
                  try {
                    await Clipboard.setData(
                      const ClipboardData(
                        text: 'https://renwu.momoaisite.com/',
                      ),
                    );
                  } catch (_) {}
                  _showSnack('已复制任务大厅网址，可在浏览器打开投稿新任务');
                },
                child: Text(
                  '复制官网地址',
                  style: TextStyle(
                    fontSize: 11,
                    color: widget.accentColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 宽屏弹窗形态的任务大厅（点停靠栏右上角放大按钮打开）
Future<void> showTaskHallDialog(
  BuildContext context, {
  required String characterId,
  required Color accentColor,
  required bool hasTargetStatusSandbox,
  ValueChanged<TaskHallItem>? onApplyToStatusSandbox,
  VoidCallback? onWorldbookImported,
  VoidCallback? onAcceptedToArcadia,
}) {
  final tokens = context.tavernTokens;
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final size = MediaQuery.sizeOf(ctx);
      final w = math.min(760.0, math.max(0.0, size.width - 32.0));
      final h = math.min(720.0, math.max(0.0, size.height - 32.0));
      return Dialog(
        backgroundColor: tokens.isDark
            ? const Color(0xFF141824)
            : const Color(0xFFF8F9FC),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: tokens.glassBorder),
        ),
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: w,
          height: h,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 10, 4),
                child: Row(
                  children: [
                    Icon(
                      Icons.assignment_outlined,
                      size: 18,
                      color: accentColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '状态栏任务大厅 · 一键填入与导入世界书',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: TaskHallPanel(
                  characterId: characterId,
                  accentColor: accentColor,
                  compact: false,
                  hasTargetStatusSandbox: hasTargetStatusSandbox,
                  onApplyToStatusSandbox: (item) {
                    Navigator.of(ctx).pop();
                    onApplyToStatusSandbox?.call(item);
                  },
                  onWorldbookImported: onWorldbookImported,
                  onAcceptedToArcadia: () {
                    Navigator.of(ctx).pop();
                    onAcceptedToArcadia?.call();
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _KindSwitchBtn extends StatelessWidget {
  const _KindSwitchBtn({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.accentColor,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? accentColor.withValues(alpha: tokens.isDark ? 0.26 : 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? accentColor.withValues(alpha: 0.5)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  count > 0 ? '$label ($count)' : label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.4,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? tokens.primaryText : tokens.secondaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.accentColor,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: selected
                  ? accentColor.withValues(alpha: tokens.isDark ? 0.24 : 0.14)
                  : tokens.primaryText.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected
                    ? accentColor.withValues(alpha: 0.5)
                    : tokens.glassBorder.withValues(alpha: 0.5),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? tokens.primaryText : tokens.secondaryText,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  const _TagPill({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10.2,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _TaskHallCard extends StatelessWidget {
  const _TaskHallCard({
    required this.item,
    required this.accentColor,
    required this.importing,
    required this.hasTargetStatusSandbox,
    required this.onPreview,
    required this.onCopy,
    required this.onAcceptToArcadia,
    required this.onApplyStatus,
    required this.onImportWorldbook,
  });

  final TaskHallItem item;
  final Color accentColor;
  final bool importing;
  final bool hasTargetStatusSandbox;
  final VoidCallback onPreview;
  final VoidCallback onCopy;
  final VoidCallback onAcceptToArcadia;
  final VoidCallback onApplyStatus;
  final VoidCallback onImportWorldbook;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final location = (item.detailMeta['location'] ?? '').toString().trim();
    return Container(
      decoration: BoxDecoration(
        color: tokens.isDark
            ? Colors.white.withValues(alpha: 0.045)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.glassBorder.withValues(alpha: 0.65)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPreview,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                          height: 1.3,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 112),
                      child: _TagPill(text: item.category, color: accentColor),
                    ),
                  ],
                ),
                if (location.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '地点：$location',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.8,
                      color: accentColor.withValues(alpha: 0.9),
                    ),
                  ),
                ],
                if (item.preview.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.2,
                      height: 1.4,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _MiniActionBtn(
                      key: Key('task_hall_arcadia_${item.id}'),
                      icon: Icons.explore_outlined,
                      label: '接取到阿卡狄亚',
                      primary: true,
                      accentColor: const Color(0xFFF472B6),
                      onTap: onAcceptToArcadia,
                    ),
                    _MiniActionBtn(
                      key: Key('task_hall_apply_${item.id}'),
                      icon: Icons.bolt_rounded,
                      label: hasTargetStatusSandbox ? '填入状态栏' : '复制应用',
                      primary: false,
                      accentColor: accentColor,
                      onTap: onApplyStatus,
                    ),
                    _MiniActionBtn(
                      key: Key('task_hall_import_${item.id}'),
                      icon: importing
                          ? Icons.hourglass_top_rounded
                          : Icons.menu_book_rounded,
                      label: importing ? '导入中…' : '导入世界书',
                      primary: false,
                      accentColor: accentColor,
                      onTap: importing ? null : onImportWorldbook,
                    ),
                    _MiniActionBtn(
                      icon: Icons.copy_rounded,
                      label: '复制',
                      primary: false,
                      accentColor: accentColor,
                      onTap: onCopy,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniActionBtn extends StatelessWidget {
  const _MiniActionBtn({
    super.key,
    required this.icon,
    required this.label,
    required this.primary,
    required this.accentColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool primary;
  final Color accentColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
          decoration: BoxDecoration(
            color: primary
                ? accentColor.withValues(alpha: tokens.isDark ? 0.26 : 0.16)
                : tokens.primaryText.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: primary
                  ? accentColor.withValues(alpha: 0.5)
                  : tokens.glassBorder.withValues(alpha: 0.65),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 12.5,
                color: primary ? accentColor : tokens.secondaryText,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: primary ? FontWeight.w700 : FontWeight.w600,
                  color: primary ? tokens.primaryText : tokens.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
