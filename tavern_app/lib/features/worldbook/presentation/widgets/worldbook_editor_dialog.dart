import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/worldbook_package.dart';
import '../worldbook_controller.dart';
import 'worldbook_diagnostics_dialog.dart';

enum _EntryFilter { all, constant, selective, disabled }

/// 弹出响应式「世界书全功能编辑器」弹窗（支持增删改词条、高级 ST 标志、一键克隆公共书并检测草稿）
Future<WorldbookPackageModel?> showWorldbookEditorDialog(
  BuildContext context, {
  required WorldbookPackageModel book,
  required String userId,
  String? chatId,
  String? focusEntryId,
}) {
  return showDialog<WorldbookPackageModel?>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => WorldbookEditorDialog(
      book: book,
      userId: userId,
      chatId: chatId,
      focusEntryId: focusEntryId,
    ),
  );
}

class WorldbookEditorDialog extends ConsumerStatefulWidget {
  const WorldbookEditorDialog({
    super.key,
    required this.book,
    required this.userId,
    this.chatId,
    this.focusEntryId,
  });

  final WorldbookPackageModel book;
  final String userId;
  final String? chatId;
  final String? focusEntryId;

  @override
  ConsumerState<WorldbookEditorDialog> createState() =>
      _WorldbookEditorDialogState();
}

class _WorldbookEditorDialogState extends ConsumerState<WorldbookEditorDialog> {
  late WorldbookPackageModel _workingBook;
  late TextEditingController _titleCtrl;
  late TextEditingController _summaryCtrl;
  late TextEditingController _tagsCtrl;
  final TextEditingController _searchCtrl = TextEditingController();
  late List<WorldbookEntryModel> _entries;

  _EntryFilter _filter = _EntryFilter.all;
  String _searchQuery = '';
  bool _metaExpanded = false;
  bool _saving = false;
  bool _forking = false;
  bool _dirty = false;
  bool _didMutateOrFork = false;

  @override
  void initState() {
    super.initState();
    _workingBook = widget.book;
    _titleCtrl = TextEditingController(text: _workingBook.title);
    _summaryCtrl = TextEditingController(text: _workingBook.summary);
    _tagsCtrl = TextEditingController(text: _workingBook.tags.join(', '));
    _entries = List<WorldbookEntryModel>.from(_workingBook.entries);

    if (widget.focusEntryId != null && widget.focusEntryId!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _openEntryById(widget.focusEntryId!.trim());
      });
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _summaryCtrl.dispose();
    _tagsCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  bool get _canEdit => _workingBook.effectiveCanEdit;

  int get _enabledCount => _entries.where((e) => e.enabled).length;
  int get _constantCount =>
      _entries.where((e) => e.enabled && e.isConstant).length;
  int get _selectiveCount =>
      _entries.where((e) => e.enabled && !e.isConstant).length;
  int get _disabledCount => _entries.where((e) => !e.enabled).length;
  int get _totalEstimatedTokens =>
      _entries.where((e) => e.enabled).fold<int>(0, (s, e) => s + e.estimatedTokens);

  List<WorldbookEntryModel> get _filteredEntries {
    final q = _searchQuery.trim().toLowerCase();
    return _entries.where((e) {
      switch (_filter) {
        case _EntryFilter.constant:
          if (!e.enabled || !e.isConstant) return false;
        case _EntryFilter.selective:
          if (!e.enabled || e.isConstant) return false;
        case _EntryFilter.disabled:
          if (e.enabled) return false;
        case _EntryFilter.all:
          break;
      }
      if (q.isEmpty) return true;
      return e.title.toLowerCase().contains(q) ||
          e.keywords.toLowerCase().contains(q) ||
          e.secondaryKeywords.toLowerCase().contains(q) ||
          e.content.toLowerCase().contains(q);
    }).toList();
  }

  void _openEntryById(String entryId) {
    final idx = _entries.indexWhere((e) => e.id == entryId);
    if (idx < 0) return;
    _openEntryEditor(index: idx, initial: _entries[idx]);
  }

  Future<void> _forkToEditable() async {
    setState(() => _forking = true);
    try {
      final cloned = await ref
          .read(worldbookLibraryProvider.notifier)
          .forkWorldbookForEdit(
            userId: widget.userId,
            source: _workingBook,
            replaceInChatId: widget.chatId,
          );
      if (!mounted) return;
      setState(() {
        _workingBook = cloned;
        _titleCtrl.text = cloned.title;
        _summaryCtrl.text = cloned.summary;
        _tagsCtrl.text = cloned.tags.join(', ');
        _entries = List<WorldbookEntryModel>.from(cloned.entries);
        _forking = false;
        _dirty = false;
        _didMutateOrFork = true;
      });
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            widget.chatId != null && widget.chatId!.isNotEmpty
                ? '已克隆为个人可编辑副本《${cloned.title}》，并已同步切换当前会话绑定'
                : '已克隆为个人可编辑副本《${cloned.title}》，现在可以自由修改并保存',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _forking = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('克隆失败：$e')),
      );
    }
  }

  Future<void> _addNewEntry() async {
    if (!_canEdit) return;
    final nextId =
        'e_${DateTime.now().microsecondsSinceEpoch}_${_entries.length + 1}';
    final draft = WorldbookEntryModel(
      id: nextId,
      title: '新词条 ${_entries.length + 1}',
      keywords: '',
      content: '',
      isConstant: false,
      order: 100,
      enabled: true,
    );
    await _openEntryEditor(index: null, initial: draft);
  }

  void _duplicateEntry(int index) {
    if (!_canEdit || index < 0 || index >= _entries.length) return;
    final src = _entries[index];
    final dup = src.copyWith(
      id: 'e_${DateTime.now().microsecondsSinceEpoch}_copy',
      title: '${src.title}（副本）',
    );
    setState(() {
      _entries.insert(index + 1, dup);
      _dirty = true;
    });
  }

  void _deleteEntry(int index) {
    if (!_canEdit || index < 0 || index >= _entries.length) return;
    final removed = _entries[index];
    setState(() {
      _entries.removeAt(index);
      _dirty = true;
    });
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        persist: false,
        content: Text('已删除词条「${removed.title}」'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (!mounted) return;
            setState(() {
              final insertAt = index.clamp(0, _entries.length);
              _entries.insert(insertAt, removed);
              _dirty = true;
            });
          },
        ),
      ),
    );
  }

  Future<void> _openEntryEditor({
    required int? index,
    required WorldbookEntryModel initial,
  }) async {
    final result = await showDialog<WorldbookEntryModel>(
      context: context,
      builder: (ctx) => _WorldbookEntryEditDialog(
        entry: initial,
        readOnly: !_canEdit,
        accentColor: _workingBook.accentColor,
      ),
    );
    if (result == null || !mounted || !_canEdit) return;
    setState(() {
      if (index == null) {
        _entries.insert(0, result);
      } else {
        _entries[index] = result;
      }
      _dirty = true;
    });
  }

  Future<void> _openDraftDiagnostics() async {
    final draftBook = _workingBook.copyWith(
      title: _titleCtrl.text.trim().isNotEmpty
          ? _titleCtrl.text.trim()
          : _workingBook.title,
      summary: _summaryCtrl.text.trim(),
      entries: List<WorldbookEntryModel>.from(_entries),
    );
    await showWorldbookDiagnosticsDialog(
      context,
      book: draftBook,
      chatId: widget.chatId,
      entriesOverride: List<WorldbookEntryModel>.from(_entries),
      onEditEntry: (entryId) {
        if (!mounted) return;
        _openEntryById(entryId);
      },
    );
  }

  Future<void> _saveChanges() async {
    if (!_canEdit || _saving) return;
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      setState(() => _metaExpanded = true);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('请填写世界书名称')),
      );
      return;
    }
    if (_entries.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('至少需要保留一条世界书词条')),
      );
      return;
    }
    final emptyIdx = _entries.indexWhere((e) => e.content.trim().isEmpty);
    if (emptyIdx >= 0) {
      final target = _entries[emptyIdx];
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('词条「${target.title}」正文不能为空，请补充内容后再保存'),
        ),
      );
      await _openEntryEditor(index: emptyIdx, initial: target);
      return;
    }

    final tags = _tagsCtrl.text
        .replaceAll('，', ',')
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();

    setState(() => _saving = true);
    try {
      final saved =
          await ref.read(worldbookLibraryProvider.notifier).updateWorldbook(
                userId: widget.userId,
                bookId: _workingBook.id,
                title: title,
                summary: _summaryCtrl.text.trim(),
                tags: tags,
                entries: List<WorldbookEntryModel>.from(_entries),
              );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(content: Text('已保存世界书《${saved.title}》（共 ${saved.entries.length} 条词条）')),
      );
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
    }
  }

  Future<void> _handleClose() async {
    if (_dirty && _canEdit) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('放弃未保存的修改？'),
          content: const Text('当前对世界书词条的修改尚未保存，直接关闭将会丢失本次改动。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('放弃修改'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    Navigator.of(context).pop(_didMutateOrFork ? _workingBook : null);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = _workingBook.accentColor;
    final screen = MediaQuery.sizeOf(context);
    final isCompact = screen.width < 600;
    final dialogMaxWidth =
        isCompact ? (screen.width - 14).clamp(280.0, 580.0) : math.min(860.0, screen.width - 56);
    final dialogMaxHeight = math.min(790.0, screen.height - (isCompact ? 24 : 44));
    final visibleEntries = _filteredEntries;

    return Dialog(
      key: const Key('worldbook_editor_dialog'),
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: isCompact ? 7 : 28,
        vertical: isCompact ? 12 : 22,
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
          child: LayoutBuilder(
            builder: (ctx, box) {
              final compactBody = isCompact || box.maxWidth < 460;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 顶部栏
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      compactBody ? 12 : 20,
                      12,
                      compactBody ? 8 : 14,
                      8,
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
                        Icons.edit_note_rounded,
                        color: accent,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  _titleCtrl.text.trim().isNotEmpty
                                      ? _titleCtrl.text.trim()
                                      : '世界书编辑器',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isCompact ? 14.5 : 16.0,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              if (_dirty && _canEdit) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.withOpacityCompat(0.22),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '未保存',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.amber.shade700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '共 ${_entries.length} 条 | 启用 $_enabledCount | 约 ~$_totalEstimatedTokens tok',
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
                    TextButton.icon(
                      key: const Key('worldbook_editor_toggle_meta_btn'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: tokens.secondaryText,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () =>
                          setState(() => _metaExpanded = !_metaExpanded),
                      icon: Icon(
                        _metaExpanded
                            ? Icons.expand_less_rounded
                            : Icons.tune_rounded,
                        size: 16,
                      ),
                      label: Text(
                        isCompact ? '信息' : (_metaExpanded ? '收起书卷信息' : '书卷信息'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      onPressed: _handleClose,
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.secondaryText,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),

              // 公共/只读世界书一键克隆引导横幅
              if (!_canEdit)
                Container(
                  key: const Key('worldbook_editor_readonly_banner'),
                  margin: EdgeInsets.fromLTRB(
                    isCompact ? 12 : 20,
                    10,
                    isCompact ? 12 : 20,
                    0,
                  ),
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: Colors.amber.withOpacityCompat(
                      tokens.isDark ? 0.14 : 0.10,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.amber.withOpacityCompat(0.42),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.lock_outline_rounded,
                              size: 17,
                              color: Colors.amber.shade700,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              widget.chatId != null && widget.chatId!.isNotEmpty
                                  ? '此为公共/官方世界书。一键克隆为个人副本后即可自由修改，并自动替换当前会话绑定。'
                                  : '此为公共/官方世界书。一键克隆为个人副本后即可自由增删改全部词条。',
                              style: TextStyle(
                                fontSize: 12.1,
                                height: 1.38,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          key: const Key('worldbook_editor_fork_btn'),
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                          ),
                          onPressed: _forking ? null : _forkToEditable,
                          icon: _forking
                              ? const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.copy_all_rounded, size: 15),
                          label: Text(
                            _forking ? '克隆中…' : '克隆为个人可编辑副本',
                            style: const TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // 可折叠的书卷元数据编辑区
              if (_metaExpanded)
                Container(
                  margin: EdgeInsets.fromLTRB(
                    isCompact ? 12 : 20,
                    10,
                    isCompact ? 12 : 20,
                    0,
                  ),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.primaryText.withOpacityCompat(0.035),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: tokens.glassBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const Key('worldbook_editor_title_input'),
                        controller: _titleCtrl,
                        readOnly: !_canEdit,
                        onChanged: (_) => setState(() => _dirty = true),
                        style: TextStyle(
                          fontSize: 13.4,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          labelText: '世界书名称',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        key: const Key('worldbook_editor_summary_input'),
                        controller: _summaryCtrl,
                        readOnly: !_canEdit,
                        minLines: 2,
                        maxLines: 3,
                        onChanged: (_) => setState(() => _dirty = true),
                        style: TextStyle(
                          fontSize: 12.8,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          labelText: '简介说明',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        key: const Key('worldbook_editor_tags_input'),
                        controller: _tagsCtrl,
                        readOnly: !_canEdit,
                        onChanged: (_) => setState(() => _dirty = true),
                        style: TextStyle(
                          fontSize: 12.6,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          labelText: '标签（逗号分隔）',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // 检索、筛选与新增词条工具栏
              Padding(
                padding: EdgeInsets.fromLTRB(
                  isCompact ? 12 : 20,
                  10,
                  isCompact ? 12 : 20,
                  8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 36,
                            child: TextField(
                              key: const Key('worldbook_editor_search_input'),
                              controller: _searchCtrl,
                              onChanged: (v) =>
                                  setState(() => _searchQuery = v),
                              style: TextStyle(
                                fontSize: 12.8,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                prefixIcon: Icon(
                                  Icons.search_rounded,
                                  size: 16,
                                  color: tokens.secondaryText,
                                ),
                                suffixIcon: _searchQuery.isNotEmpty
                                    ? IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: const Icon(
                                          Icons.cancel_rounded,
                                          size: 15,
                                        ),
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() => _searchQuery = '');
                                        },
                                      )
                                    : null,
                                hintText: '搜索词条标题、关键词或正文…',
                                hintStyle: TextStyle(
                                  fontSize: 12.2,
                                  color: tokens.secondaryText,
                                ),
                                filled: true,
                                fillColor:
                                    tokens.primaryText.withOpacityCompat(0.045),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide:
                                      BorderSide(color: tokens.glassBorder),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide:
                                      BorderSide(color: tokens.glassBorder),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          key: const Key('worldbook_editor_add_entry_btn'),
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: Colors.white,
                            minimumSize: const Size(0, 36),
                            padding: EdgeInsets.symmetric(
                              horizontal: isCompact ? 10 : 14,
                            ),
                          ),
                          onPressed: _canEdit ? _addNewEntry : null,
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: Text(
                            isCompact ? '新增' : '新增词条',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _filterChip(
                            tokens,
                            accent,
                            '全部 (${_entries.length})',
                            _EntryFilter.all,
                          ),
                          const SizedBox(width: 6),
                          _filterChip(
                            tokens,
                            const Color(0xFF3B82F6),
                            '蓝灯常驻 ($_constantCount)',
                            _EntryFilter.constant,
                          ),
                          const SizedBox(width: 6),
                          _filterChip(
                            tokens,
                            const Color(0xFF10B981),
                            '绿灯触发 ($_selectiveCount)',
                            _EntryFilter.selective,
                          ),
                          const SizedBox(width: 6),
                          _filterChip(
                            tokens,
                            Colors.grey,
                            '已停用 ($_disabledCount)',
                            _EntryFilter.disabled,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // 词条列表
              Expanded(
                child: visibleEntries.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _entries.isEmpty
                                ? '暂无词条，点击右上角「新增词条」添加第一条世界观设定'
                                : '没有匹配当前筛选条件的词条',
                            style: TextStyle(
                              fontSize: 13,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: EdgeInsets.fromLTRB(
                          isCompact ? 12 : 20,
                          2,
                          isCompact ? 12 : 20,
                          12,
                        ),
                        itemCount: visibleEntries.length,
                        itemBuilder: (ctx, i) {
                          final entry = visibleEntries[i];
                          final realIndex = _entries.indexOf(entry);
                          return _buildEntryCard(
                            tokens,
                            accent,
                            entry,
                            realIndex,
                            compactBody,
                          );
                        },
                      ),
              ),

              // 底部操作栏
              Divider(height: 1, color: tokens.glassBorder),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  isCompact ? 12 : 20,
                  10,
                  isCompact ? 12 : 20,
                  12,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('worldbook_editor_diagnose_btn'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: accent,
                        side: BorderSide(color: accent.withOpacityCompat(0.5)),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                      ),
                      onPressed: _openDraftDiagnostics,
                      icon: const Icon(
                        Icons.health_and_safety_outlined,
                        size: 16,
                      ),
                      label: Text(
                        isCompact ? '检测草稿' : '检测当前词条',
                        style: const TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          onPressed: _handleClose,
                          child: const Text('取消'),
                        ),
                        const SizedBox(width: 6),
                        if (_canEdit)
                          FilledButton.icon(
                            key: const Key('worldbook_editor_save_btn'),
                            style: FilledButton.styleFrom(
                              backgroundColor: accent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                            ),
                            onPressed: _saving ? null : _saveChanges,
                            icon: _saving
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.save_rounded, size: 17),
                            label: Text(
                              _saving ? '保存中…' : '保存修改',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
            },
          ),
        ),
      ),
    );
  }

  Widget _filterChip(
    TavernThemeTokens tokens,
    Color color,
    String label,
    _EntryFilter value,
  ) {
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 11.8,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? color : tokens.secondaryText,
        ),
      ),
      selected: selected,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      selectedColor: color.withOpacityCompat(0.18),
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _buildEntryCard(
    TavernThemeTokens tokens,
    Color accent,
    WorldbookEntryModel entry,
    int realIndex,
    bool isCompact,
  ) {
    final dotColor = !entry.enabled
        ? Colors.grey
        : (entry.isConstant
            ? const Color(0xFF3B82F6)
            : const Color(0xFF10B981));
    final flagBadges = <String>[
      if (entry.ignoreBudget) '无视限额',
      if (entry.excludeRecursion) '不可递归',
      if (entry.preventRecursion) '防递归',
      if (entry.delayUntilRecursion) '延迟递归',
      if (!entry.selective) '忽略次级过滤',
      if (entry.caseSensitive == true) '区分大小写',
      if (entry.matchWholeWords == true) '全词匹配',
      if (entry.entryScanDepth != null) '深度 ${entry.entryScanDepth}',
    ];

    return Container(
      key: Key('worldbook_editor_entry_${entry.id}'),
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: tokens.primaryText.withOpacityCompat(
          entry.enabled ? 0.04 : 0.02,
        ),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: entry.content.trim().isEmpty
              ? Colors.redAccent.withOpacityCompat(0.55)
              : tokens.glassBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.6,
                    fontWeight: FontWeight.w700,
                    color: entry.enabled
                        ? tokens.primaryText
                        : tokens.secondaryText,
                  ),
                ),
              ),
              if (!isCompact) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: dotColor.withOpacityCompat(0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${entry.isConstant ? "常驻" : "触发"} | #${entry.order} | ~${entry.estimatedTokens} tok',
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w700,
                      color: dotColor,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Switch.adaptive(
                key: Key('worldbook_editor_toggle_${entry.id}'),
                value: entry.enabled,
                activeThumbColor: accent,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: _canEdit
                    ? (val) {
                        setState(() {
                          _entries[realIndex] = entry.copyWith(enabled: val);
                          _dirty = true;
                        });
                      }
                    : null,
              ),
            ],
          ),
          if (isCompact) ...[
            const SizedBox(height: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: dotColor.withOpacityCompat(0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '${entry.isConstant ? "常驻" : "触发"} | #${entry.order} | ~${entry.estimatedTokens} tok',
                style: TextStyle(
                  fontSize: 10.6,
                  fontWeight: FontWeight.w700,
                  color: dotColor,
                ),
              ),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            entry.isConstant
                ? '触发策略：蓝灯常驻（静态区优先注入）'
                : '主关键词：${entry.keywords.trim().isEmpty ? "（未设置关键词，将无法触发）" : entry.keywords}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.8,
              color: (!entry.isConstant && entry.keywords.trim().isEmpty)
                  ? Colors.redAccent
                  : tokens.secondaryText,
            ),
          ),
          if (entry.secondaryKeywords.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              '次级过滤：${entry.secondaryKeywords}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.4,
                color: tokens.secondaryText,
              ),
            ),
          ],
          if (flagBadges.isNotEmpty) ...[
            const SizedBox(height: 5),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              children: flagBadges
                  .map(
                    (b) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withOpacityCompat(0.13),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        b,
                        style: TextStyle(
                          fontSize: 10.4,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            entry.content.trim().isEmpty
                ? '正文为空，请点击编辑补充内容'
                : entry.content.trim(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.2,
              height: 1.4,
              color: entry.content.trim().isEmpty
                  ? Colors.redAccent
                  : tokens.narrationText,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              alignment: WrapAlignment.end,
              children: [
                TextButton.icon(
                  key: Key('worldbook_editor_edit_entry_${entry.id}'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: accent,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () =>
                      _openEntryEditor(index: realIndex, initial: entry),
                  icon: Icon(
                    _canEdit ? Icons.edit_rounded : Icons.visibility_outlined,
                    size: 14,
                  ),
                  label: Text(
                    _canEdit ? '编辑词条' : '查看详情',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_canEdit) ...[
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: tokens.secondaryText,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => _duplicateEntry(realIndex),
                    icon: const Icon(Icons.copy_rounded, size: 14),
                    label: const Text('复制', style: TextStyle(fontSize: 12)),
                  ),
                  TextButton.icon(
                    key: Key('worldbook_editor_delete_entry_${entry.id}'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: Colors.redAccent,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => _deleteEntry(realIndex),
                    icon: const Icon(Icons.delete_outline_rounded, size: 14),
                    label: const Text('删除', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WorldbookEntryEditDialog extends StatefulWidget {
  const _WorldbookEntryEditDialog({
    required this.entry,
    required this.readOnly,
    required this.accentColor,
  });

  final WorldbookEntryModel entry;
  final bool readOnly;
  final Color accentColor;

  @override
  State<_WorldbookEntryEditDialog> createState() =>
      _WorldbookEntryEditDialogState();
}

class _WorldbookEntryEditDialogState extends State<_WorldbookEntryEditDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _keywordsCtrl;
  late final TextEditingController _secondaryCtrl;
  late final TextEditingController _orderCtrl;
  late final TextEditingController _contentCtrl;
  late final TextEditingController _scanDepthCtrl;

  late bool _enabled;
  late bool _isConstant;
  late int _selectiveLogic;
  late bool _ignoreBudget;
  late bool _excludeRecursion;
  late bool _preventRecursion;
  late bool _delayUntilRecursion;
  late bool _selective;
  bool? _caseSensitive;
  bool? _matchWholeWords;

  @override
  void initState() {
    super.initState();
    final e = widget.entry;
    _titleCtrl = TextEditingController(text: e.title);
    _keywordsCtrl = TextEditingController(text: e.keywords);
    _secondaryCtrl = TextEditingController(text: e.secondaryKeywords);
    _orderCtrl = TextEditingController(text: e.order.toString());
    _contentCtrl = TextEditingController(text: e.content);
    _scanDepthCtrl = TextEditingController(
      text: e.entryScanDepth != null ? e.entryScanDepth.toString() : '',
    );

    _enabled = e.enabled;
    _isConstant = e.isConstant;
    _selectiveLogic = e.selectiveLogic.clamp(0, 3);
    _ignoreBudget = e.ignoreBudget;
    _excludeRecursion = e.excludeRecursion;
    _preventRecursion = e.preventRecursion;
    _delayUntilRecursion = e.delayUntilRecursion;
    _selective = e.selective;
    _caseSensitive = e.caseSensitive;
    _matchWholeWords = e.matchWholeWords;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _keywordsCtrl.dispose();
    _secondaryCtrl.dispose();
    _orderCtrl.dispose();
    _contentCtrl.dispose();
    _scanDepthCtrl.dispose();
    super.dispose();
  }

  int _estimateTokens(String text) {
    return widget.entry.copyWith(content: text).estimatedTokens;
  }

  void _apply() {
    if (widget.readOnly) {
      Navigator.of(context).pop();
      return;
    }
    final title = _titleCtrl.text.trim().isNotEmpty
        ? _titleCtrl.text.trim()
        : '未命名词条';
    final content = _contentCtrl.text.trim();
    if (content.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('请填写词条正文内容')),
      );
      return;
    }
    final orderVal = int.tryParse(_orderCtrl.text.trim()) ?? 100;
    final rawDepth = _scanDepthCtrl.text.trim();
    final parsedDepth = rawDepth.isEmpty ? null : int.tryParse(rawDepth);
    final keysText = _keywordsCtrl.text.trim();

    final updated = widget.entry.copyWith(
      title: title,
      keywords: keysText.isEmpty && _isConstant ? '常驻设定' : keysText,
      secondaryKeywords: _secondaryCtrl.text.trim(),
      selectiveLogic: _selectiveLogic,
      content: content,
      isConstant: _isConstant,
      order: orderVal.clamp(0, 9999),
      enabled: _enabled,
      ignoreBudget: _ignoreBudget,
      excludeRecursion: _excludeRecursion,
      preventRecursion: _preventRecursion,
      delayUntilRecursion: _delayUntilRecursion,
      selective: _selective,
      caseSensitive: _caseSensitive,
      clearCaseSensitive: _caseSensitive == null,
      matchWholeWords: _matchWholeWords,
      clearMatchWholeWords: _matchWholeWords == null,
      entryScanDepth: parsedDepth?.clamp(0, 100),
      clearEntryScanDepth: parsedDepth == null,
    );
    Navigator.of(context).pop(updated);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.accentColor;
    final ro = widget.readOnly;
    final estTok = _estimateTokens(_contentCtrl.text);

    return AlertDialog(
      key: const Key('worldbook_entry_edit_dialog'),
      backgroundColor: tokens.surfaceElevated,
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      title: Row(
        children: [
          Icon(
            ro ? Icons.article_outlined : Icons.edit_rounded,
            color: accent,
            size: 19,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              ro ? '查看词条详情' : '编辑词条设置',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(
              Icons.close_rounded,
              color: tokens.secondaryText,
              size: 19,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('worldbook_entry_title_input'),
                controller: _titleCtrl,
                readOnly: ro,
                style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
                decoration: InputDecoration(
                  labelText: '词条标题（备注名）',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    key: const Key('worldbook_entry_mode_constant'),
                    label: const Text('蓝灯常驻（静态区）'),
                    selected: _isConstant,
                    selectedColor:
                        const Color(0xFF3B82F6).withOpacityCompat(0.24),
                    onSelected: ro ? null : (_) => setState(() => _isConstant = true),
                  ),
                  ChoiceChip(
                    key: const Key('worldbook_entry_mode_selective'),
                    label: const Text('绿灯关键词触发（动态区）'),
                    selected: !_isConstant,
                    selectedColor:
                        const Color(0xFF10B981).withOpacityCompat(0.24),
                    onSelected:
                        ro ? null : (_) => setState(() => _isConstant = false),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '启用',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: tokens.secondaryText,
                        ),
                      ),
                      Switch.adaptive(
                        value: _enabled,
                        activeThumbColor: accent,
                        onChanged:
                            ro ? null : (v) => setState(() => _enabled = v),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      key: const Key('worldbook_entry_keywords_input'),
                      controller: _keywordsCtrl,
                      readOnly: ro,
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.primaryText,
                      ),
                      decoration: InputDecoration(
                        labelText: _isConstant
                            ? '主关键词（常驻模式可选）'
                            : '主关键词（逗号分隔，支持 /正则/i）',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 1,
                    child: TextField(
                      controller: _orderCtrl,
                      readOnly: ro,
                      keyboardType: TextInputType.number,
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.primaryText,
                      ),
                      decoration: InputDecoration(
                        labelText: '顺序',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _secondaryCtrl,
                      readOnly: ro,
                      style: TextStyle(
                        fontSize: 12.8,
                        color: tokens.primaryText,
                      ),
                      decoration: InputDecoration(
                        labelText: '次级过滤关键词（可选）',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 1,
                    child: DropdownButtonFormField<int>(
                      initialValue: _selectiveLogic,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: '过滤逻辑',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      dropdownColor: tokens.surfaceElevated,
                      style: TextStyle(
                        fontSize: 12.4,
                        color: tokens.primaryText,
                      ),
                      items: const [
                        DropdownMenuItem(value: 0, child: Text('与任意')),
                        DropdownMenuItem(value: 1, child: Text('非全部')),
                        DropdownMenuItem(value: 2, child: Text('非任意')),
                        DropdownMenuItem(value: 3, child: Text('与全部')),
                      ],
                      onChanged: ro
                          ? null
                          : (v) {
                              if (v != null) {
                                setState(() => _selectiveLogic = v);
                              }
                            },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Text(
                    '词条正文内容',
                    style: TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w600,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${_contentCtrl.text.trim().length} 字 | 约 ~$estTok tok',
                    style: TextStyle(
                      fontSize: 11.4,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              TextField(
                key: const Key('worldbook_entry_content_input'),
                controller: _contentCtrl,
                readOnly: ro,
                minLines: 5,
                maxLines: 10,
                onChanged: (_) => setState(() {}),
                style: TextStyle(
                  fontSize: 13.0,
                  height: 1.48,
                  color: tokens.primaryText,
                ),
                decoration: InputDecoration(
                  hintText: '输入要注入给 AI 的世界观、角色设定、地点或事件规则…',
                  filled: true,
                  fillColor: tokens.primaryText.withOpacityCompat(0.04),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ExpansionTile(
                key: const Key('worldbook_entry_advanced_tile'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 6),
                title: Text(
                  'SillyTavern 高级预算与递归标志',
                  style: TextStyle(
                    fontSize: 12.8,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                children: [
                  SwitchListTile.adaptive(
                    key: const Key('worldbook_entry_ignore_budget_switch'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeThumbColor: accent,
                    title: const Text('无视回复限额 (ignoreBudget)'),
                    subtitle: const Text('即便超出单书 Token 预算也强制完整注入'),
                    value: _ignoreBudget,
                    onChanged:
                        ro ? null : (v) => setState(() => _ignoreBudget = v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeThumbColor: accent,
                    title: const Text('不可递归 (excludeRecursion)'),
                    subtitle: const Text('不会被其他词条的正文递归触发'),
                    value: _excludeRecursion,
                    onChanged: ro
                        ? null
                        : (v) => setState(() => _excludeRecursion = v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeThumbColor: accent,
                    title: const Text('防止进一步递归 (preventRecursion)'),
                    subtitle: const Text('本词条正文不会去激活其他词条'),
                    value: _preventRecursion,
                    onChanged: ro
                        ? null
                        : (v) => setState(() => _preventRecursion = v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeThumbColor: accent,
                    title: const Text('延迟到递归 (delayUntilRecursion)'),
                    subtitle: const Text('首轮扫描忽略，仅在其他词条触发后递归激活'),
                    value: _delayUntilRecursion,
                    onChanged: ro
                        ? null
                        : (v) => setState(() => _delayUntilRecursion = v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeThumbColor: accent,
                    title: const Text('启用次级关键词过滤 (selective)'),
                    subtitle: const Text('关闭时忽略次级关键词与过滤逻辑'),
                    value: _selective,
                    onChanged:
                        ro ? null : (v) => setState(() => _selective = v),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: _caseSensitive == null
                              ? 0
                              : (_caseSensitive! ? 1 : 2),
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: '区分大小写',
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          dropdownColor: tokens.surfaceElevated,
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.primaryText,
                          ),
                          items: const [
                            DropdownMenuItem(value: 0, child: Text('跟随全局')),
                            DropdownMenuItem(value: 1, child: Text('区分大小写')),
                            DropdownMenuItem(value: 2, child: Text('忽略大小写')),
                          ],
                          onChanged: ro
                              ? null
                              : (v) {
                                  setState(() {
                                    _caseSensitive =
                                        v == 0 ? null : (v == 1);
                                  });
                                },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: _matchWholeWords == null
                              ? 0
                              : (_matchWholeWords! ? 1 : 2),
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: '全词匹配',
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          dropdownColor: tokens.surfaceElevated,
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.primaryText,
                          ),
                          items: const [
                            DropdownMenuItem(value: 0, child: Text('跟随全局')),
                            DropdownMenuItem(value: 1, child: Text('仅全词')),
                            DropdownMenuItem(value: 2, child: Text('允许子串')),
                          ],
                          onChanged: ro
                              ? null
                              : (v) {
                                  setState(() {
                                    _matchWholeWords =
                                        v == 0 ? null : (v == 1);
                                  });
                                },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _scanDepthCtrl,
                    readOnly: ro,
                    keyboardType: TextInputType.number,
                    style: TextStyle(
                      fontSize: 12.6,
                      color: tokens.primaryText,
                    ),
                    decoration: InputDecoration(
                      labelText: '单条独立扫描深度（留空跟随全局，0=不限条数）',
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(ro ? '关闭' : '取消'),
        ),
        if (!ro)
          FilledButton(
            key: const Key('worldbook_entry_apply_btn'),
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Colors.white,
            ),
            onPressed: _apply,
            child: const Text('确定应用'),
          ),
      ],
    );
  }
}
