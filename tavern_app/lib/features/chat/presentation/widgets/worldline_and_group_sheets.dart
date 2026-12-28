import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/layout/tavern_adaptive_metrics.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../characters/domain/character.dart';
import '../../domain/chat_studio_models.dart';

class _WorldlineDialog extends StatefulWidget {
  const _WorldlineDialog({
    required this.characterName,
    required this.accentColor,
    required this.prefillForkMessageId,
    required this.prefillForkFloor,
    required this.onFetchTree,
    required this.onCreateFork,
    required this.onSwitchWorldline,
    required this.onDiffWorldlines,
    required this.onMergeNodeToActive,
    required this.onDeleteWorldline,
    this.onStartNewChat,
    this.onImportJsonl,
  });

  final String characterName;
  final Color accentColor;
  final String? prefillForkMessageId;
  final int? prefillForkFloor;
  final Future<List<WorldlineNodeModel>> Function() onFetchTree;
  final Future<List<WorldlineNodeModel>> Function({
    required String name,
    required String tag,
    required String summary,
    String? forkFromMessageId,
    bool switchImmediately,
  }) onCreateFork;
  final Future<void> Function(String worldlineId) onSwitchWorldline;
  final Future<WorldlineDiffResult> Function(String leftId, String rightId)
      onDiffWorldlines;
  final Future<void> Function(String sourceWorldlineId, int seq)
      onMergeNodeToActive;
  final Future<List<WorldlineNodeModel>> Function(String worldlineId)
      onDeleteWorldline;
  final Future<bool> Function()? onStartNewChat;
  final Future<bool> Function()? onImportJsonl;

  @override
  State<_WorldlineDialog> createState() => _WorldlineDialogState();
}

class _WorldlineDialogState extends State<_WorldlineDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late Future<List<WorldlineNodeModel>> _tree;

  final _name = TextEditingController();
  final _tag = TextEditingController();
  final _summary = TextEditingController();

  bool _switchImmediately = false;
  String? _left;
  String? _right;
  WorldlineDiffResult? _diff;

  bool _busy = false;
  bool _comparing = false;
  int _diffRequestId = 0;

  @override
  void initState() {
    super.initState();

    _tabs = TabController(length: 2, vsync: this);
    _tree = widget.onFetchTree();

    final floor = widget.prefillForkFloor;
    _name.text = floor == null ? '分支线 #1' : '从第 $floor 楼分叉';
    _switchImmediately = widget.prefillForkMessageId != null;
  }

  @override
  void dispose() {
    _tabs.dispose();
    _name.dispose();
    _tag.dispose();
    _summary.dispose();
    super.dispose();
  }

  void _invalidateDiff() {
    _diffRequestId++;
    _diff = null;
    _comparing = false;
  }

  Future<void> _refresh() async {
    if (!mounted) return;

    setState(() {
      _invalidateDiff();
      _tree = widget.onFetchTree();
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _create() async {
    if (_busy) return;

    final name = _name.text.trim();

    if (name.isEmpty) {
      _showMessage('请输入世界线名称');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _busy = true);

    try {
      await widget.onCreateFork(
        name: name,
        tag: _tag.text.trim(),
        summary: _summary.text.trim(),
        forkFromMessageId: widget.prefillForkMessageId,
        switchImmediately: _switchImmediately,
      );

      if (!mounted) return;

      _name.clear();
      _tag.clear();
      _summary.clear();

      await _refresh();
    } catch (error) {
      _showMessage('创建分叉失败：$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _switchWorldline(String id) async {
    if (_busy) return;

    setState(() => _busy = true);

    try {
      await widget.onSwitchWorldline(id);

      if (mounted) {
        await _refresh();
      }
    } catch (error) {
      _showMessage('切换世界线失败：$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _deleteWorldline(String id) async {
    if (_busy) return;

    setState(() => _busy = true);

    try {
      await widget.onDeleteWorldline(id);

      if (!mounted) return;

      if (_left == id) _left = null;
      if (_right == id) _right = null;

      await _refresh();
    } catch (error) {
      _showMessage('删除世界线失败：$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _compare(String leftId, String rightId) async {
    if (_comparing) return;

    FocusScope.of(context).unfocus();

    final requestId = ++_diffRequestId;

    setState(() {
      _left = leftId;
      _right = rightId;
      _comparing = true;
      _diff = null;
    });

    try {
      final result = await widget.onDiffWorldlines(leftId, rightId);

      if (!mounted || requestId != _diffRequestId) return;

      setState(() => _diff = result);
    } catch (error) {
      if (mounted && requestId == _diffRequestId) {
        _showMessage('世界线对比失败：$error');
      }
    } finally {
      if (mounted && requestId == _diffRequestId) {
        setState(() => _comparing = false);
      }
    }
  }

  Future<void> _mergeNode(String source, int seq) async {
    if (_busy) return;

    setState(() => _busy = true);

    try {
      await widget.onMergeNodeToActive(source, seq);

      if (mounted) {
        _showMessage('已带回当前主线');
      }
    } catch (error) {
      _showMessage('带回主线失败：$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;

    return TavernAdaptiveDialogShell(
      preferredMaxWidth: 960,
      preferredMaxHeight: 760,
      backgroundColor: t.surfaceElevated,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compactHeight = constraints.maxHeight < 400;
          final narrow = constraints.maxWidth < 480;
          final veryShort = constraints.maxHeight < 240;

          final tabBar = TabBar(
            controller: _tabs,
            labelColor: widget.accentColor,
            indicatorColor: widget.accentColor,
            isScrollable: narrow || compactHeight,
            tabAlignment: narrow || compactHeight
                ? TabAlignment.start
                : TabAlignment.fill,
            labelPadding: EdgeInsets.symmetric(
              horizontal: narrow ? 12 : 16,
            ),
            tabs: [
              Tab(
                child: Text(
                  narrow ? '世界线与分叉' : '世界线树与分叉',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Tab(
                child: Text(
                  narrow ? '双线对比' : '双线并排对比 (Diff)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          );

          final closeButton = IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!compactHeight)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 16 : 22,
                    narrow ? 8 : 14,
                    8,
                    4,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.account_tree_rounded,
                        color: widget.accentColor,
                        size: narrow ? 21 : 24,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          narrow ? '历史对话与世界线' : '历史对话与世界线树 · 剧情分叉与对比',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: narrow
                              ? Theme.of(context).textTheme.titleMedium
                              : Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      if (widget.onImportJsonl != null) ...[
                        const SizedBox(width: 6),
                        OutlinedButton.icon(
                          key: const Key('worldline_import_jsonl_btn'),
                          onPressed: _busy
                              ? null
                              : () async {
                                  final ok = await widget.onImportJsonl!();
                                  if (ok && mounted) {
                                    await _refresh();
                                  }
                                },
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 6,
                            ),
                          ),
                          icon: const Icon(
                            Icons.file_upload_outlined,
                            size: 15,
                          ),
                          label: Text(
                            narrow ? '导入' : '导入 .jsonl',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                      if (widget.onStartNewChat != null) ...[
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          key: const Key('worldline_start_new_chat_btn'),
                          onPressed: _busy
                              ? null
                              : () async {
                                  final started =
                                      await widget.onStartNewChat!();
                                  if (started && mounted) {
                                    Navigator.of(context).pop();
                                  }
                                },
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                          ),
                          icon: const Icon(
                            Icons.add_comment_outlined,
                            size: 16,
                          ),
                          label: const Text(
                            '开启新聊天',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                      closeButton,
                    ],
                  ),
                ),
              if (compactHeight)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: veryShort
                        ? math.min(48.0, constraints.maxHeight * .4)
                        : 52,
                  ),
                  child: ClipRect(
                    child: SingleChildScrollView(
                      primary: false,
                      physics: const ClampingScrollPhysics(),
                      child: Row(
                        children: [
                          Expanded(child: tabBar),
                          closeButton,
                        ],
                      ),
                    ),
                  ),
                )
              else
                tabBar,
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _treeTab(),
                    _diffTab(),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String hint, {
    int maxLines = 1,
  }) {
    return TextField(
      controller: controller,
      enabled: !_busy,
      maxLines: maxLines,
      textInputAction:
          maxLines == 1 ? TextInputAction.next : TextInputAction.newline,
      scrollPadding: const EdgeInsets.all(24),
      decoration: InputDecoration(
        hintText: hint,
        hintMaxLines: 1,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 9,
        ),
      ),
    );
  }

  Widget _treeTab() {
    final t = context.tavernTokens;

    return FutureBuilder<List<WorldlineNodeModel>>(
      future: _tree,
      builder: (context, snap) {
        final nodes = snap.data ?? <WorldlineNodeModel>[];

        return LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 480;
            final outerPadding = narrow ? 12.0 : 16.0;
            final cardPadding = narrow ? 12.0 : 15.0;

            return ListView(
              key: const PageStorageKey<String>('worldline_tree_tab'),
              primary: false,
              keyboardDismissBehavior:
                  ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.fromLTRB(
                outerPadding,
                outerPadding,
                outerPadding,
                outerPadding + 12,
              ),
              children: [
                Container(
                  padding: EdgeInsets.all(cardPadding),
                  decoration: BoxDecoration(
                    color: t.surfaceGlass,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: widget.accentColor.withOpacityCompat(.3),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '新建分叉世界线',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (widget.prefillForkMessageId != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '将从第 ${widget.prefillForkFloor ?? 0} 楼分叉，'
                            '原世界线自动完整保留',
                            style: TextStyle(color: widget.accentColor),
                          ),
                        ),
                      const SizedBox(height: 8),
                      if (constraints.maxWidth >= 560)
                        Row(
                          children: [
                            Expanded(child: _field(_name, '世界线名称')),
                            const SizedBox(width: 10),
                            Expanded(child: _field(_tag, '标签，如 HE路线 / 黑化线')),
                          ],
                        )
                      else ...[
                        _field(_name, '世界线名称'),
                        const SizedBox(height: 8),
                        _field(_tag, '标签，如 HE路线 / 黑化线'),
                      ],
                      const SizedBox(height: 8),
                      _field(_summary, '简介', maxLines: 1),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          alignment: WrapAlignment.spaceBetween,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Switch.adaptive(
                                  value: _switchImmediately,
                                  onChanged: _busy
                                      ? null
                                      : (value) {
                                          setState(() {
                                            _switchImmediately = value;
                                          });
                                        },
                                  activeThumbColor: widget.accentColor,
                                  activeTrackColor: widget.accentColor
                                      .withOpacityCompat(.35),
                                ),
                                const SizedBox(width: 4),
                                const Text('创建后立即切换到此世界线'),
                              ],
                            ),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 44),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                              ),
                              onPressed: _busy ? null : _create,
                              icon: _busy
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.add_rounded, size: 20),
                              label: const Text(
                                '创建分叉',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                if (snap.connectionState == ConnectionState.waiting)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: CircularProgressIndicator(),
                    ),
                  )
                else if (snap.hasError)
                  _loadError(snap.error)
                else if (nodes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text(
                        '暂无世界线',
                        style: TextStyle(color: t.secondaryText),
                      ),
                    ),
                  )
                else
                  ...nodes.map(_nodeCard),
              ],
            );
          },
        );
      },
    );
  }

  Widget _loadError(Object? error) {
    final t = context.tavernTokens;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline_rounded,
            color: t.secondaryText,
          ),
          const SizedBox(height: 8),
          Text(
            '世界线加载失败${error == null ? '' : '：$error'}',
            textAlign: TextAlign.center,
            style: TextStyle(color: t.secondaryText),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重新加载'),
          ),
        ],
      ),
    );
  }

  Widget _nodeCard(WorldlineNodeModel n) {
    final t = context.tavernTokens;

    return LayoutBuilder(
      builder: (context, constraints) {
        final indent = math.min(n.depth, 4) * 16.0;

        // 在极窄窗口中额外保留节点正文所需的最小空间。
        final safeIndent = math.min(
          math.max(0.0, indent),
          math.max(0.0, constraints.maxWidth - 180.0),
        );

        final narrow = constraints.maxWidth - safeIndent < 380;

        return Padding(
          padding: EdgeInsets.only(
            left: safeIndent,
            bottom: 10,
          ),
          child: Container(
            padding: EdgeInsets.all(narrow ? 10 : 13),
            decoration: BoxDecoration(
              color: t.surfaceGlass,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: n.isActive ? widget.accentColor : t.glassBorder,
                width: n.isActive ? 1.5 : 1,
              ),
            ),
            child: LayoutBuilder(
              builder: (context, innerConstraints) {
                final width = innerConstraints.maxWidth;
                final showBadgesBelow =
                    width < 360 || MediaQuery.textScalerOf(context).scale(14) > 20;

                final badges = <Widget>[
                  if (n.tag.isNotEmpty)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: showBadgesBelow
                            ? width
                            : math.min(150.0, width * .28),
                      ),
                      child: _badge(n.tag),
                    ),
                  if (n.isActive)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: showBadgesBelow
                            ? width
                            : math.min(110.0, width * .25),
                      ),
                      child: _badge(
                        '当前主线',
                        color: Colors.green,
                      ),
                    ),
                ];

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.trip_origin_rounded,
                          size: 16,
                          color: widget.accentColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            n.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (!showBadgesBelow && badges.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Wrap(
                              alignment: WrapAlignment.end,
                              spacing: 6,
                              runSpacing: 5,
                              children: badges,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (showBadgesBelow && badges.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: badges,
                      ),
                    ],
                    if (n.summary.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        n.summary,
                        style: TextStyle(color: t.secondaryText),
                      ),
                    ],
                    const SizedBox(height: 7),
                    Text(
                      '${n.forkFromSeq <= 0 ? '根世界线' : '自第 ${n.forkFromSeq} 楼分叉'}'
                      ' · ${n.messageCount} 条消息',
                      style: TextStyle(
                        fontSize: 12,
                        color: t.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!n.isActive)
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _switchWorldline(n.id),
                            child: const Text(
                              '切到此线（设为主线）',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        TextButton(
                          onPressed: () {
                            FocusScope.of(context).unfocus();

                            setState(() {
                              _left = n.id;

                              if (_right == n.id) {
                                _right = null;
                              }

                              _invalidateDiff();
                            });

                            _tabs.animateTo(1);
                          },
                          child: const Text('发起对比'),
                        ),
                        if (!n.isActive && n.parentWorldlineId != null)
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _deleteWorldline(n.id),
                            style: TextButton.styleFrom(
                              foregroundColor:
                                  Theme.of(context).colorScheme.error,
                            ),
                            child: const Text('删除'),
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _badge(String text, {Color? color}) {
    final c = color ?? widget.accentColor;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 8,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: c.withOpacityCompat(.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          color: c,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _diffTab() {
    return FutureBuilder<List<WorldlineNodeModel>>(
      future: _tree,
      builder: (context, snap) {
        final nodes = snap.data ?? <WorldlineNodeModel>[];

        if (snap.connectionState == ConnectionState.waiting &&
            nodes.isEmpty) {
          return const Center(
            child: CircularProgressIndicator(),
          );
        }

        if (snap.hasError) {
          return SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(16),
            child: _loadError(snap.error),
          );
        }

        final leftId = nodes.any((node) => node.id == _left)
            ? _left
            : nodes.isNotEmpty
                ? nodes.first.id
                : null;

        String? rightId = nodes.any((node) => node.id == _right)
            ? _right
            : null;

        if (rightId == null && nodes.isNotEmpty) {
          rightId = nodes.firstWhere(
            (node) => node.id != leftId,
            orElse: () => nodes.first,
          ).id;
        }

        final selectedRightId = rightId;
        final diff = _diff;

        return LayoutBuilder(
          builder: (context, outerConstraints) {
            final padding = outerConstraints.maxWidth < 480 ? 12.0 : 16.0;

            return Padding(
              padding: EdgeInsets.symmetric(horizontal: padding),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 560;
                  final stackedSelectors = constraints.maxWidth < 660;

                  final leftSelector = _select(
                    '左侧世界线',
                    leftId,
                    nodes,
                    (value) {
                      setState(() {
                        _left = value;
                        _right = selectedRightId;
                        _invalidateDiff();
                      });
                    },
                  );

                  final rightSelector = _select(
                    '右侧世界线',
                    selectedRightId,
                    nodes,
                    (value) {
                      setState(() {
                        _left = leftId;
                        _right = value;
                        _invalidateDiff();
                      });
                    },
                  );

                  final compareButton = FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: stackedSelectors
                          ? const Size.fromHeight(44)
                          : const Size(0, 52),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                    ),
                    onPressed: leftId == null ||
                            selectedRightId == null ||
                            _comparing ||
                            snap.connectionState == ConnectionState.waiting
                        ? null
                        : () => _compare(leftId, selectedRightId),
                    child: _comparing
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          )
                        : const Text(
                            '开始并排对比',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  );

                  final selectorBar = stackedSelectors
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            leftSelector,
                            const SizedBox(height: 14),
                            rightSelector,
                            const SizedBox(height: 12),
                            compareButton,
                          ],
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: leftSelector),
                            const SizedBox(width: 12),
                            Expanded(child: rightSelector),
                            const SizedBox(width: 12),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: constraints.maxWidth * .28,
                              ),
                              child: compareButton,
                            ),
                          ],
                        );

                  return CustomScrollView(
                    key: const PageStorageKey<String>('worldline_diff_tab'),
                    primary: false,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: padding + 4,
                            bottom: 16,
                          ),
                          child: selectorBar,
                        ),
                      ),
                      if (nodes.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 24,
                            ),
                            child: Center(
                              child: Text(
                                '暂无可对比的世界线',
                                style: TextStyle(
                                  color:
                                      context.tavernTokens.secondaryText,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (diff != null) ...[
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                _badge(
                                  '公共前缀 ${diff.commonPrefixCount} 楼',
                                ),
                                _badge('分叉点第 ${diff.forkSeq} 楼'),
                                _badge('差异 ${diff.divergenceCount} 处'),
                              ],
                            ),
                          ),
                        ),
                        SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              return _diffRow(
                                diff.rows[index],
                                isWide: isWide,
                                leftId: leftId,
                                rightId: selectedRightId,
                              );
                            },
                            childCount: diff.rows.length,
                          ),
                        ),
                      ],
                      SliverToBoxAdapter(
                        child: SizedBox(height: padding + 8),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        );
      },
    );
  }

  Widget _select(
    String label,
    String? value,
    List<WorldlineNodeModel> nodes,
    ValueChanged<String?> onChanged,
  ) {
    final selectedValue =
        nodes.any((node) => node.id == value) ? value : null;
    final tokens = context.tavernTokens;

    return InputDecorator(
      isEmpty: selectedValue == null,
      decoration: InputDecoration(
        labelText: label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        isDense: true,
        enabled: nodes.isNotEmpty,
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 10, 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: ValueKey<String>(
            'worldline_${label}_${selectedValue ?? ''}',
          ),
          value: selectedValue,
          isExpanded: true,
          isDense: true,
          dropdownColor: tokens.surfaceElevated,
          style: TextStyle(color: tokens.primaryText, fontSize: 13.5),
          alignment: AlignmentDirectional.centerStart,
          menuMaxHeight: 360,
          borderRadius: BorderRadius.circular(14),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          hint: const Text(
            '请选择世界线',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          items: nodes.map((node) {
            return DropdownMenuItem<String>(
              value: node.id,
              child: Text(
                node.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            );
          }).toList(),
          selectedItemBuilder: (context) {
            return nodes.map<Widget>((node) {
              return Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            }).toList();
          },
          onChanged: nodes.isEmpty ? null : onChanged,
        ),
      ),
    );
  }

  Widget _diffRow(
    WorldlineDiffRow r, {
    required bool isWide,
    required String? leftId,
    required String? rightId,
  }) {
    final color = r.status == 'changed'
        ? Colors.amber
        : r.status == 'left_only'
            ? Colors.cyan
            : r.status == 'right_only'
                ? Colors.pinkAccent
                : Colors.grey;

    Widget buildCell(
      String? rawRole,
      String? rawContent,
      String? source, {
      required String sideLabel,
    }) {
      final role = (rawRole ?? '').isEmpty ? '空槽位' : rawRole!;
      final content = rawContent ?? '';

      return Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: color.withOpacityCompat(.08),
          border: Border.all(
            color: color.withOpacityCompat(.55),
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${isWide ? '' : '$sideLabel · '}$role · 第 ${r.seq} 楼',
              style: TextStyle(
                fontSize: 11,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 5),
            Text(content.isEmpty ? '（无内容）' : content),
            if (source != null &&
                content.isNotEmpty &&
                r.status != 'same')
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _busy ? null : () => _mergeNode(source, r.seq),
                  child: const Text(
                    '带回当前主线',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final leftBox = buildCell(
      r.leftRole,
      r.leftContent,
      leftId,
      sideLabel: '左侧世界线',
    );

    final rightBox = buildCell(
      r.rightRole,
      r.rightContent,
      rightId,
      sideLabel: '右侧世界线',
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: isWide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: leftBox),
                const SizedBox(width: 10),
                Expanded(child: rightBox),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                leftBox,
                const SizedBox(height: 8),
                rightBox,
              ],
            ),
    );
  }
}

Future<void> showWorldlineTreeDialog({
  required BuildContext context,
  required String characterName,
  required Color accentColor,
  String? prefillForkMessageId,
  int? prefillForkFloor,
  required Future<List<WorldlineNodeModel>> Function() onFetchTree,
  required Future<List<WorldlineNodeModel>> Function({
    required String name,
    required String tag,
    required String summary,
    String? forkFromMessageId,
    bool switchImmediately,
  }) onCreateFork,
  required Future<void> Function(String worldlineId) onSwitchWorldline,
  required Future<WorldlineDiffResult> Function(String leftId, String rightId)
      onDiffWorldlines,
  required Future<void> Function(String sourceWorldlineId, int seq)
      onMergeNodeToActive,
  required Future<List<WorldlineNodeModel>> Function(String worldlineId)
      onDeleteWorldline,
  Future<bool> Function()? onStartNewChat,
  Future<bool> Function()? onImportJsonl,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _WorldlineDialog(
      characterName: characterName,
      accentColor: accentColor,
      prefillForkMessageId: prefillForkMessageId,
      prefillForkFloor: prefillForkFloor,
      onFetchTree: onFetchTree,
      onCreateFork: onCreateFork,
      onSwitchWorldline: onSwitchWorldline,
      onDiffWorldlines: onDiffWorldlines,
      onMergeNodeToActive: onMergeNodeToActive,
      onDeleteWorldline: onDeleteWorldline,
      onStartNewChat: onStartNewChat,
      onImportJsonl: onImportJsonl,
    ),
  );
}

/// 同一张角色卡「开启新聊天」确认与开场白选择弹窗
Future<({String title, bool archiveCurrent, int openingBranchIndex})?>
    showStartNewChatDialog(
  BuildContext context, {
  required String characterName,
  required Color accentColor,
  List<String> openingGreetings = const <String>[],
  int currentMessageCount = 1,
}) {
  return showDialog<
      ({String title, bool archiveCurrent, int openingBranchIndex})>(
    context: context,
    builder: (ctx) => _StartNewChatDialog(
      characterName: characterName,
      accentColor: accentColor,
      openingGreetings: openingGreetings,
      currentMessageCount: currentMessageCount,
    ),
  );
}

class _StartNewChatDialog extends StatefulWidget {
  const _StartNewChatDialog({
    required this.characterName,
    required this.accentColor,
    required this.openingGreetings,
    required this.currentMessageCount,
  });

  final String characterName;
  final Color accentColor;
  final List<String> openingGreetings;
  final int currentMessageCount;

  @override
  State<_StartNewChatDialog> createState() => _StartNewChatDialogState();
}

class _StartNewChatDialogState extends State<_StartNewChatDialog> {
  final TextEditingController _titleCtrl = TextEditingController();
  bool _archiveCurrent = true;
  int _openingIndex = 0;

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;
    final hasMultiOpenings = widget.openingGreetings.length > 1;
    final previewGreeting = hasMultiOpenings
        ? widget.openingGreetings[
            _openingIndex.clamp(0, widget.openingGreetings.length - 1)]
        : '';

    return AlertDialog(
      backgroundColor: t.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: widget.accentColor.withOpacityCompat(0.32)),
      ),
      title: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: widget.accentColor.withOpacityCompat(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.add_comment_rounded,
              size: 19,
              color: widget.accentColor,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '为「${widget.characterName}」开启新聊天',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
                color: t.primaryText,
              ),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将使用同一张角色卡从开场白重新开启一段全新对话；已绑定的世界书、提示词预设、生成温度与玩家身份设置都会完整保留。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: t.secondaryText,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('start_new_chat_title_input'),
                controller: _titleCtrl,
                maxLength: 48,
                decoration: InputDecoration(
                  labelText: '新聊天名称（可选）',
                  hintText: '留空则自动命名为「新聊天 #N」',
                  isDense: true,
                  counterText: '',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Material(
                color: t.surfaceGlass.withOpacityCompat(0.45),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: t.glassBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: SwitchListTile(
                  key: const Key('start_new_chat_archive_switch'),
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 2,
                  ),
                  title: Text(
                    '自动归档保留当前对话（共 ${widget.currentMessageCount} 条）',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: t.primaryText,
                    ),
                  ),
                  subtitle: Text(
                    _archiveCurrent
                        ? '当前对话将存入「历史对话 / 世界线」，随时可以一键切回'
                        : '不归档，直接清空当前对话并从开场白重新开始',
                    style: TextStyle(
                      fontSize: 11.8,
                      color: t.secondaryText,
                    ),
                  ),
                  value: _archiveCurrent,
                  onChanged: (v) => setState(() => _archiveCurrent = v),
                ),
              ),
              if (hasMultiOpenings) ...[
                const SizedBox(height: 14),
                Text(
                  '选择开场白版本（共 ${widget.openingGreetings.length} 个）',
                  style: TextStyle(
                    fontSize: 12.8,
                    fontWeight: FontWeight.w600,
                    color: t.primaryText,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: List.generate(widget.openingGreetings.length, (i) {
                    return ChoiceChip(
                      label: Text('开场白 ${i + 1}'),
                      selected: _openingIndex == i,
                      onSelected: (_) => setState(() => _openingIndex = i),
                      visualDensity: VisualDensity.compact,
                    );
                  }),
                ),
                if (previewGreeting.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: t.surfaceGlass.withOpacityCompat(0.42),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.glassBorder),
                    ),
                    child: Text(
                      previewGreeting.trim(),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: t.secondaryText,
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const Key('start_new_chat_confirm_btn'),
          style: FilledButton.styleFrom(
            backgroundColor: widget.accentColor,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.of(context).pop((
            title: _titleCtrl.text.trim(),
            archiveCurrent: _archiveCurrent,
            openingBranchIndex: _openingIndex,
          )),
          icon: const Icon(Icons.add_comment_rounded, size: 17),
          label: const Text('立即开启新聊天'),
        ),
      ],
    );
  }
}

Future<void> showGroupTheaterDialog({
  required BuildContext context,
  required CharacterCardModel primaryCharacter,
  required List<CharacterCardModel> allCharacters,
  required GroupTheaterConfig currentConfig,
  required Color accentColor,
  required Future<GroupTheaterConfig> Function({
    required bool enabled,
    required List<String> memberCharacterIds,
    required GroupTurnPolicy turnPolicy,
    required List<String> mutedCharacterIds,
  }) onSaveConfig,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _GroupDialog(
      primary: primaryCharacter,
      characters: allCharacters,
      config: currentConfig,
      accent: accentColor,
      onSave: onSaveConfig,
    ),
  );
}

class _GroupDialog extends StatefulWidget {
  const _GroupDialog({
    required this.primary,
    required this.characters,
    required this.config,
    required this.accent,
    required this.onSave,
  });

  final CharacterCardModel primary;
  final List<CharacterCardModel> characters;
  final GroupTheaterConfig config;
  final Color accent;

  final Future<GroupTheaterConfig> Function({
    required bool enabled,
    required List<String> memberCharacterIds,
    required GroupTurnPolicy turnPolicy,
    required List<String> mutedCharacterIds,
  }) onSave;

  @override
  State<_GroupDialog> createState() => _GroupDialogState();
}

class _GroupDialogState extends State<_GroupDialog> {
  late bool enabled;
  late GroupTurnPolicy policy;
  late Set<String> members;
  late Set<String> muted;

  bool _saving = false;

  @override
  void initState() {
    super.initState();

    enabled = widget.config.enabled;
    policy = widget.config.turnPolicy;

    members = widget.config.members.map((member) => member.id).toSet()
      ..add(widget.primary.id);

    muted = {...widget.config.mutedCharacterIds}
      ..remove(widget.primary.id)
      ..retainAll(members);
  }

  void _close() {
    if (_saving) return;
    Navigator.of(context).pop();
  }

  Future<void> _save() async {
    if (_saving) return;

    FocusScope.of(context).unfocus();

    setState(() => _saving = true);

    try {
      await widget.onSave(
        enabled: enabled,
        memberCharacterIds: members.toList(),
        turnPolicy: policy,
        mutedCharacterIds: muted
            .where(
              (id) => members.contains(id) && id != widget.primary.id,
            )
            .toList(),
      );

      if (!mounted) return;

      final messenger = ScaffoldMessenger.maybeOf(context);

      Navigator.of(context).pop();

      messenger?.showSnackBar(
        const SnackBar(
          content: Text('群聊剧场配置已保存'),
        ),
      );
    } catch (error) {
      if (!mounted) return;

      setState(() => _saving = false);

      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('保存群聊配置失败：$error'),
        ),
      );
    }
  }

  void _setMember(String id, bool selected) {
    if (_saving || id == widget.primary.id) return;
    if (selected && !members.contains(id) && members.length >= 6) return;

    setState(() {
      if (selected) {
        members.add(id);
      } else {
        members.remove(id);
        muted.remove(id);
      }
    });
  }

  void _setMuted(String id, bool value) {
    if (_saving ||
        id == widget.primary.id ||
        !members.contains(id)) {
      return;
    }

    setState(() {
      if (value) {
        muted.add(id);
      } else {
        muted.remove(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;

    return TavernAdaptiveDialogShell(
      preferredMaxWidth: 640,
      preferredMaxHeight: 740,
      backgroundColor: t.surfaceElevated,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 480;
          final short = constraints.maxHeight < 420;

          final horizontalPadding = narrow ? 14.0 : 22.0;

          final header = _buildHeader(
            context,
            narrow: narrow,
            short: short,
            horizontalPadding: horizontalPadding,
          );

          final footer = _buildFooter(
            context,
            narrow: narrow,
            short: short,
            horizontalPadding: horizontalPadding,
          );

          // 极端矮窗下，标题和操作栏分别限制最大高度，
          // 使中间席位及策略区域始终拥有独立滚动空间。
          final headerMaxHeight = constraints.maxHeight * .30;
          final footerMaxHeight = constraints.maxHeight * .35;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: headerMaxHeight,
                ),
                child: SingleChildScrollView(
                  primary: false,
                  physics: const ClampingScrollPhysics(),
                  child: header,
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: const PageStorageKey<String>(
                    'group_theater_config_scroll',
                  ),
                  primary: false,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    short ? 10 : 16,
                    horizontalPadding,
                    short ? 12 : 20,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildEnabledCard(context),
                      const SizedBox(height: 20),
                      _sectionTitle(
                        context,
                        icon: Icons.auto_awesome_rounded,
                        title: '导演轮流发言策略',
                      ),
                      const SizedBox(height: 10),
                      ...GroupTurnPolicy.values.map(
                        (option) => Padding(
                          padding: const EdgeInsets.only(bottom: 9),
                          child: _buildPolicyOption(context, option),
                        ),
                      ),
                      const SizedBox(height: 12),
                      _sectionTitle(
                        context,
                        icon: Icons.groups_rounded,
                        title: '参演角色席位',
                        trailing: '${members.length} / 6',
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '房主固定参演，最多可邀请 5 位其他角色。'
                        '静音席位保留在剧场中，但不参与发言。',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(
                              color: t.secondaryText,
                              height: 1.5,
                            ),
                      ),
                      const SizedBox(height: 12),
                      if (!widget.characters.any(
                        (character) => character.id == widget.primary.id,
                      ))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 9),
                          child: _buildSeatCard(context, widget.primary),
                        ),
                      ...widget.characters.map(
                        (character) => Padding(
                          padding: const EdgeInsets.only(bottom: 9),
                          child: _buildSeatCard(context, character),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: footerMaxHeight,
                ),
                child: SingleChildScrollView(
                  primary: false,
                  physics: const ClampingScrollPhysics(),
                  child: footer,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context, {
    required bool narrow,
    required bool short,
    required double horizontalPadding,
  }) {
    final t = context.tavernTokens;

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: t.glassBorder),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          short ? 2 : 10,
          8,
          short ? 2 : 10,
        ),
        child: Row(
          children: [
            Icon(
              Icons.theater_comedy_rounded,
              color: widget.accent,
              size: narrow ? 22 : 26,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '多角色群聊剧场',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: narrow
                    ? Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        )
                    : Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
              ),
            ),
            IconButton(
              tooltip: '关闭群聊配置',
              onPressed: _saving ? null : _close,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context, {
    required bool narrow,
    required bool short,
    required double horizontalPadding,
  }) {
    final t = context.tavernTokens;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        border: Border(
          top: BorderSide(color: t.glassBorder),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          short ? 5 : 12,
          horizontalPadding,
          short ? 5 : 14,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactActions = constraints.maxWidth < 340;
            final scaledFont = MediaQuery.textScalerOf(context).scale(14);

            final cancelButton = TextButton(
              onPressed: _saving ? null : _close,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: EdgeInsets.symmetric(
                  horizontal: compactActions ? 10 : 20,
                  vertical: 12,
                ),
              ),
              child: const Text(
                '取消',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            );

            final saveButton = FilledButton(
              onPressed: _saving ? null : _save,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: EdgeInsets.symmetric(
                  horizontal: compactActions ? 12 : 22,
                  vertical: 12,
                ),
              ),
              child: _saving
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (!compactActions && scaledFont <= 20) ...[
                          const Icon(
                            Icons.check_rounded,
                            size: 20,
                          ),
                          const SizedBox(width: 7),
                        ],
                        const Flexible(
                          child: Text(
                            '保存群聊配置',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
            );

            if (constraints.maxWidth < 220 ||
                (scaledFont > 24 && !short)) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  saveButton,
                  const SizedBox(height: 4),
                  cancelButton,
                ],
              );
            }

            if (narrow || compactActions || scaledFont > 20) {
              return Row(
                children: [
                  Flexible(
                    flex: 2,
                    child: cancelButton,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 5,
                    child: saveButton,
                  ),
                ],
              );
            }

            return Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Flexible(child: cancelButton),
                const SizedBox(width: 12),
                Flexible(
                  flex: 2,
                  child: saveButton,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildEnabledCard(BuildContext context) {
    final t = context.tavernTokens;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
      decoration: BoxDecoration(
        color: enabled
            ? widget.accent.withOpacityCompat(.09)
            : t.surfaceGlass,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: enabled
              ? widget.accent.withOpacityCompat(.35)
              : t.glassBorder,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '开启多角色群聊剧场',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  '可邀请最多 5 位其他角色同台演出，'
                  '每位角色保留独立立绘、头像与专属声线。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: t.secondaryText,
                        height: 1.5,
                      ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            label: '开启多角色群聊剧场',
            child: Switch.adaptive(
              value: enabled,
              activeThumbColor: widget.accent,
              activeTrackColor: widget.accent.withOpacityCompat(.35),
              onChanged: _saving
                  ? null
                  : (value) => setState(() => enabled = value),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? trailing,
  }) {
    return Row(
      children: [
        Icon(
          icon,
          color: widget.accent,
          size: 20,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          Flexible(
            fit: FlexFit.loose,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                color: widget.accent.withOpacityCompat(.13),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                trailing,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: widget.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPolicyOption(
    BuildContext context,
    GroupTurnPolicy option,
  ) {
    final t = context.tavernTokens;
    final selected = policy == option;
    final radius = BorderRadius.circular(14);

    void selectOption() {
      if (_saving || selected) return;
      setState(() => policy = option);
    }

    return Semantics(
      container: true,
      checked: selected,
      enabled: !_saving,
      inMutuallyExclusiveGroup: true,
      label: '${option.label}，${option.description}',
      onTap: _saving ? null : selectOption,
      child: ExcludeSemantics(
        child: Material(
          color: selected
              ? widget.accent.withOpacityCompat(.10)
              : t.surfaceGlass,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: selected
                  ? widget.accent.withOpacityCompat(.65)
                  : t.glassBorder,
              width: selected ? 1.4 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: radius,
            onTap: _saving ? null : selectOption,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 23,
                      color: selected
                          ? widget.accent
                          : t.secondaryText,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            option.label,
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(
                                  color: selected ? widget.accent : null,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            option.description,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: t.secondaryText,
                                  height: 1.45,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSeatCard(
    BuildContext context,
    CharacterCardModel character,
  ) {
    final t = context.tavernTokens;

    final primary = character.id == widget.primary.id;
    final inRoom = members.contains(character.id);
    final isMuted = muted.contains(character.id);
    final canChange = !_saving && !primary && (inRoom || members.length < 6);

    final radius = BorderRadius.circular(14);

    final checkbox = Semantics(
      label: primary
          ? '${character.name}，房主常驻'
          : '${character.name}，加入参演席位',
      child: Checkbox(
        value: inRoom,
        activeColor: widget.accent,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        onChanged: canChange
            ? (value) => _setMember(character.id, value == true)
            : null,
      ),
    );

    final characterInfo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          character.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
        ),
        const SizedBox(height: 3),
        Text(
          '${character.title}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: t.secondaryText,
                height: 1.4,
              ),
        ),
      ],
    );

    Widget buildStatus() {
      if (primary) {
        return Container(
          padding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: widget.accent.withOpacityCompat(.14),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Text(
            '房主 · 常驻',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: widget.accent,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      }

      return Semantics(
        label: '${character.name}，${isMuted ? '静音旁观' : '参与发言'}',
        child: FilterChip(
          selected: isMuted,
          showCheckmark: false,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          selectedColor: widget.accent.withOpacityCompat(.16),
          side: BorderSide(
            color: isMuted
                ? widget.accent.withOpacityCompat(.55)
                : t.glassBorder,
          ),
          avatar: Icon(
            isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
            size: 17,
            color: isMuted ? widget.accent : t.secondaryText,
          ),
          label: Text(
            isMuted ? '静音旁观' : '参与发言',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onSelected: _saving
              ? null
              : (value) => _setMuted(character.id, value),
        ),
      );
    }

    return Material(
      color: inRoom
          ? widget.accent.withOpacityCompat(.055)
          : t.surfaceGlass,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: inRoom
              ? widget.accent.withOpacityCompat(.26)
              : t.glassBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked = constraints.maxWidth < 410 ||
              MediaQuery.textScalerOf(context).scale(14) > 19;

          final hasStatus = primary || inRoom;

          return Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    checkbox,
                    const SizedBox(width: 4),
                    Expanded(
                      flex: 3,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: canChange
                            ? () => _setMember(character.id, !inRoom)
                            : null,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: 48,
                          ),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: characterInfo,
                          ),
                        ),
                      ),
                    ),
                    if (!stacked && hasStatus) ...[
                      const SizedBox(width: 10),
                      Flexible(
                        flex: 2,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: buildStatus(),
                        ),
                      ),
                    ],
                  ],
                ),
                if (stacked && hasStatus)
                  Padding(
                    padding: const EdgeInsets.only(
                      left: 8,
                      top: 4,
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        buildStatus(),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class GroupTheaterSeatStrip extends StatelessWidget {
  const GroupTheaterSeatStrip({
    super.key,
    required this.config,
    required this.selectedMentionIds,
    required this.accentColor,
    required this.onToggleMention,
    required this.onOpenGroupSettings,
    required this.onTriggerDirectorTurn,
    this.isGenerating = false,
    this.compact = false,
  });

  final GroupTheaterConfig config;
  final Set<String> selectedMentionIds;
  final Color accentColor;
  final ValueChanged<String> onToggleMention;
  final VoidCallback onOpenGroupSettings;
  final VoidCallback onTriggerDirectorTurn;
  final bool isGenerating;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (!config.isGroupActive) {
      return const SizedBox.shrink();
    }

    final t = context.tavernTokens;
    final targetHeight = compact ? 46.0 : 58.0;

    return SizedBox(
      height: targetHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.surfaceGlass,
          border: Border(
            bottom: BorderSide(color: t.glassBorder),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;

            final narrow = width < 420;
            final veryNarrow = width < 300;
            final useShortBadge = compact || narrow;

            final horizontalPadding = width < 260
                ? 2.0
                : narrow
                    ? 6.0
                    : 10.0;

            final availableWidth = math.max(
              0.0,
              width - horizontalPadding * 2,
            );

            final preferredActionWidth = narrow ? 48.0 : 52.0;
            final actionWidth = math.min(
              preferredActionWidth,
              availableWidth * .32,
            );

            final remainingWidth = math.max(
              0.0,
              availableWidth - actionWidth * 2,
            );

            final showBadge = remainingWidth >= 100;
            final badgeGap = showBadge ? (veryNarrow ? 4.0 : 8.0) : 0.0;

            final badgeMaxWidth = useShortBadge
                ? math.min(58.0, remainingWidth * .38)
                : math.min(190.0, remainingWidth * .40);

            final badgeLabel = useShortBadge
                ? '群聊'
                : '群聊 · ${config.turnPolicy.label}';

            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPadding,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (showBadge) ...[
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: badgeMaxWidth,
                        maxHeight: math.max(0.0, height - 8),
                      ),
                      child: Tooltip(
                        message: '群聊 · ${config.turnPolicy.label}',
                        child: Semantics(
                          label: '群聊，发言策略：${config.turnPolicy.label}',
                          child: ExcludeSemantics(
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: compact ? 7 : 9,
                                vertical: compact ? 5 : 7,
                              ),
                              decoration: BoxDecoration(
                                color: accentColor.withOpacityCompat(.15),
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.center,
                                child: Text(
                                  badgeLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: accentColor,
                                    fontSize: 12,
                                    height: 1.2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: badgeGap),
                  ],
                  Expanded(
                    child: ListView.separated(
                      key: const PageStorageKey<String>(
                        'group_theater_seat_strip',
                      ),
                      primary: false,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      itemCount: config.members.length,
                      separatorBuilder: (_, __) => SizedBox(
                        width: compact ? 5 : 7,
                      ),
                      itemBuilder: (context, index) {
                        final member = config.members[index];
                        final selected =
                            selectedMentionIds.contains(member.id);

                        final status = member.isMuted
                            ? '静音旁观'
                            : selected
                                ? '已点名'
                                : '参与发言';

                        final semanticLabel =
                            '${member.name}，$status，点击切换点名';

                        final maxChipWidth = narrow
                            ? math.min(180.0, width * .60)
                            : math.min(260.0, width * .38);

                        final chipHeight = math.min(
                          compact ? 40.0 : 48.0,
                          math.max(0.0, height - 4),
                        );

                        return Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: math.max(64.0, maxChipWidth),
                              maxHeight: chipHeight,
                            ),
                            child: Semantics(
                              container: true,
                              button: true,
                              selected: selected,
                              label: semanticLabel,
                              onTap: () => onToggleMention(member.id),
                              child: ExcludeSemantics(
                                child: Material(
                                  color: selected
                                      ? accentColor.withOpacityCompat(.18)
                                      : t.surfaceGlass,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(22),
                                    side: BorderSide(
                                      color: selected
                                          ? accentColor
                                          : t.glassBorder,
                                      width: selected ? 1.3 : 1,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(22),
                                    onTap: () => onToggleMention(member.id),
                                    child: Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: compact ? 10 : 12,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              member.name,
                                              maxLines: 1,
                                              overflow:
                                                  TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: compact ? 12 : 13,
                                                fontWeight: selected
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                                color: selected
                                                    ? accentColor
                                                    : null,
                                              ),
                                            ),
                                          ),
                                          if (member.isMuted) ...[
                                            const SizedBox(width: 4),
                                            Icon(
                                              Icons.mic_off_rounded,
                                              size: compact ? 15 : 17,
                                              color: t.secondaryText,
                                            ),
                                          ] else if (selected) ...[
                                            const SizedBox(width: 4),
                                            Icon(
                                              Icons.alternate_email_rounded,
                                              size: compact ? 15 : 17,
                                              color: accentColor,
                                            ),
                                            if (!compact && !narrow)
                                              Flexible(
                                                child: Text(
                                                  '点名中',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: accentColor,
                                                    fontSize: 12,
                                                    fontWeight:
                                                        FontWeight.w500,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  _actionButton(
                    label: '让 TA 接话',
                    icon: Icons.record_voice_over_rounded,
                    width: actionWidth,
                    height: height,
                    onPressed:
                        isGenerating ? null : onTriggerDirectorTurn,
                  ),
                  _actionButton(
                    label: '编排席位',
                    icon: Icons.tune_rounded,
                    width: actionWidth,
                    height: height,
                    onPressed: onOpenGroupSettings,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _actionButton({
    required String label,
    required IconData icon,
    required double width,
    required double height,
    required VoidCallback? onPressed,
  }) {
    final buttonHeight = math.min(
      compact ? 46.0 : 52.0,
      height,
    );

    final iconSize = math.min(
      compact ? 22.0 : 24.0,
      math.max(0.0, math.min(width, buttonHeight) - 8),
    );

    return SizedBox(
      width: width,
      height: buttonHeight,
      child: Semantics(
        container: true,
        button: true,
        enabled: onPressed != null,
        label: label,
        onTap: onPressed,
        child: ExcludeSemantics(
          child: IconButton(
            tooltip: label,
            onPressed: onPressed,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(
              width: width,
              height: buttonHeight,
            ),
            style: IconButton.styleFrom(
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.standard,
            ),
            iconSize: iconSize,
            icon: Icon(icon),
          ),
        ),
      ),
    );
  }
}