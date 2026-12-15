import 'dart:async';

import 'package:flutter/material.dart';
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

  Future<void> _refresh() async {
    setState(() => _tree = widget.onFetchTree());
  }

  Future<void> _create() async {
    if (_name.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      await widget.onCreateFork(
        name: _name.text.trim(),
        tag: _tag.text.trim(),
        summary: _summary.text.trim(),
        forkFromMessageId: widget.prefillForkMessageId,
        switchImmediately: _switchImmediately,
      );
      if (mounted) {
        _name.clear();
        _tag.clear();
        _summary.clear();
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;
    return Dialog(
      backgroundColor: t.surfaceElevated,
      insetPadding: const EdgeInsets.all(18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980, maxHeight: 760),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 12, 8),
              child: Row(
                children: [
                  Icon(Icons.account_tree_rounded, color: widget.accentColor),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('世界线分支树 · 剧情分叉与对比',
                        style: Theme.of(context).textTheme.titleLarge),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            TabBar(
              controller: _tabs,
              labelColor: widget.accentColor,
              tabs: const [
                Tab(text: '世界线树与分叉'),
                Tab(text: '双线并排对比 (Diff)'),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [_treeTab(), _diffTab()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String hint, {int maxLines = 1}) {
    return TextField(
      controller: c,
      maxLines: maxLines,
      decoration: InputDecoration(hintText: hint, isDense: true),
    );
  }

  Widget _treeTab() {
    final t = context.tavernTokens;
    return FutureBuilder<List<WorldlineNodeModel>>(
      future: _tree,
      builder: (context, snap) {
        final nodes = snap.data ?? <WorldlineNodeModel>[];
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: t.surfaceGlass,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: widget.accentColor.withOpacityCompat(.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('新建分叉世界线',
                      style: Theme.of(context).textTheme.titleMedium),
                  if (widget.prefillForkMessageId != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '将从第 ${widget.prefillForkFloor ?? 0} 楼分叉，原世界线自动完整保留',
                        style: TextStyle(color: widget.accentColor),
                      ),
                    ),
                  const SizedBox(height: 10),
                  _field(_name, '世界线名称'),
                  const SizedBox(height: 8),
                  _field(_tag, '标签，如 HE路线 / 黑化线'),
                  const SizedBox(height: 8),
                  _field(_summary, '简介', maxLines: 2),
                  Row(
                    children: [
                      Switch.adaptive(
                        value: _switchImmediately,
                        onChanged: (v) => setState(() => _switchImmediately = v),
                        activeColor: widget.accentColor,
                      ),
                      const Text('创建后立即切换到此世界线'),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: _busy ? null : _create,
                        icon: const Icon(Icons.add),
                        label: const Text('创建分叉'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (snap.connectionState == ConnectionState.waiting)
              const Center(child: CircularProgressIndicator())
            else
              ...nodes.map(_nodeCard),
          ],
        );
      },
    );
  }

  Widget _nodeCard(WorldlineNodeModel n) {
    final t = context.tavernTokens;
    return Padding(
      padding: EdgeInsets.only(left: n.depth * 20.0, bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: t.surfaceGlass,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: n.isActive
                ? widget.accentColor
                : t.glassBorder,
            width: n.isActive ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.trip_origin, size: 16, color: widget.accentColor),
              const SizedBox(width: 8),
              Expanded(child: Text(n.name,
                  style: const TextStyle(fontWeight: FontWeight.bold))),
              if (n.tag.isNotEmpty) _badge(n.tag),
              if (n.isActive) ...[
                const SizedBox(width: 6),
                _badge('当前主线', color: Colors.green),
              ],
            ]),
            const SizedBox(height: 7),
            Text(n.summary, style: TextStyle(color: t.secondaryText)),
            const SizedBox(height: 7),
            Text(
              '${n.forkFromSeq <= 0 ? '根世界线' : '自第 ${n.forkFromSeq} 楼分叉'} · ${n.messageCount} 条消息',
              style: TextStyle(fontSize: 12, color: t.secondaryText),
            ),
            Wrap(
              spacing: 6,
              children: [
                if (!n.isActive)
                  TextButton(
                    onPressed: () async {
                      await widget.onSwitchWorldline(n.id);
                      if (mounted) await _refresh();
                    },
                    child: const Text('切到此线（设为主线）'),
                  ),
                TextButton(
                  onPressed: () {
                    _left = n.id;
                    _tabs.animateTo(1);
                  },
                  child: const Text('发起对比'),
                ),
                if (!n.isActive && n.parentWorldlineId != null)
                  TextButton(
                    onPressed: () async {
                      await widget.onDeleteWorldline(n.id);
                      if (mounted) await _refresh();
                    },
                    child: const Text('删除'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, {Color? color}) {
    final c = color ?? widget.accentColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withOpacityCompat(.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: c)),
    );
  }

  Widget _diffTab() {
    return FutureBuilder<List<WorldlineNodeModel>>(
      future: _tree,
      builder: (context, snap) {
        final nodes = snap.data ?? <WorldlineNodeModel>[];
        _left ??= nodes.isNotEmpty ? nodes.first.id : null;
        _right ??= nodes.length > 1 ? nodes[1].id : _left;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(children: [
              Expanded(child: _select('左侧世界线', _left, nodes,
                  (v) => setState(() => _left = v))),
              const SizedBox(width: 10),
              Expanded(child: _select('右侧世界线', _right, nodes,
                  (v) => setState(() => _right = v))),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _left == null || _right == null
                    ? null
                    : () async {
                        final d = await widget.onDiffWorldlines(_left!, _right!);
                        if (mounted) setState(() => _diff = d);
                      },
                child: const Text('开始并排对比'),
              ),
            ]),
            if (_diff != null) ...[
              const SizedBox(height: 15),
              Wrap(spacing: 8, children: [
                _badge('公共前缀 ${_diff!.commonPrefixCount} 楼'),
                _badge('分叉点第 ${_diff!.forkSeq} 楼'),
                _badge('差异 ${_diff!.divergenceCount} 处'),
              ]),
              const SizedBox(height: 12),
              ..._diff!.rows.map(_diffRow),
            ],
          ],
        );
      },
    );
  }

  Widget _select(String label, String? value, List<WorldlineNodeModel> nodes,
      ValueChanged<String?> onChanged) {
    return DropdownButtonFormField<String>(
      value: nodes.any((n) => n.id == value) ? value : null,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: nodes
          .map((n) => DropdownMenuItem(value: n.id, child: Text(n.name)))
          .toList(),
      onChanged: onChanged,
    );
  }

  Widget _diffRow(WorldlineDiffRow r) {
    final wide = MediaQuery.sizeOf(context).width >= 620;
    final color = r.status == 'changed'
        ? Colors.amber
        : r.status == 'left_only'
            ? Colors.cyan
            : r.status == 'right_only'
                ? Colors.pinkAccent
                : Colors.grey;
    Widget buildCell(String? rawRole, String? rawContent, String? source) {
      final role = (rawRole ?? '').isEmpty ? '空槽位' : rawRole!;
      final content = rawContent ?? '';
      return Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: color.withOpacityCompat(.08),
          border: Border.all(color: color.withOpacityCompat(.55)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$role · 第 ${r.seq} 楼',
                style: TextStyle(fontSize: 11, color: color)),
            const SizedBox(height: 5),
            Text(content.isEmpty ? '（无内容）' : content),
            if (source != null && content.isNotEmpty && r.status != 'same')
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () async {
                    await widget.onMergeNodeToActive(source, r.seq);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已带回当前主线')));
                    }
                  },
                  child: const Text('带回当前主线'),
                ),
              ),
          ],
        ),
      );
    }

    final leftBox = buildCell(r.leftRole, r.leftContent, _left);
    final rightBox = buildCell(r.rightRole, r.rightContent, _right);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: wide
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
}) {
  return showDialog(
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
    ),
  );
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
  return showDialog(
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

  @override
  void initState() {
    super.initState();
    enabled = widget.config.enabled;
    policy = widget.config.turnPolicy;
    members = widget.config.members.map((e) => e.id).toSet()..add(widget.primary.id);
    muted = {...widget.config.mutedCharacterIds};
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('多角色群聊剧场'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    Text('开启多角色群聊剧场'),
                    Text('可邀请最多 5 位其他角色同台演出，每位角色保留独立立绘、头像与专属声线。'),
                  ])),
              Switch.adaptive(value: enabled, onChanged: (v) => setState(() => enabled = v)),
            ]),
            const Divider(),
            const Text('导演轮流发言策略'),
            ...GroupTurnPolicy.values.map((p) => RadioListTile<GroupTurnPolicy>(
              value: p, groupValue: policy, title: Text(p.label),
              subtitle: Text(p.description),
              onChanged: (v) => setState(() => policy = v!),
            )),
            const Text('参演角色席位'),
            ...widget.characters.map((c) {
              final primary = c.id == widget.primary.id;
              final inRoom = members.contains(c.id);
              return Row(children: [
                Expanded(child: Text('${c.name} · ${c.title}')),
                if (primary) const Text('房主·常驻'),
                Checkbox(
                  value: inRoom,
                  onChanged: primary ? null : (v) {
                    setState(() {
                      if (v == true && members.length < 6) {
                        members.add(c.id);
                      } else if (v != true) {
                        members.remove(c.id);
                        muted.remove(c.id);
                      }
                    });
                  },
                ),
                if (inRoom && !primary)
                  FilterChip(
                    label: Text(muted.contains(c.id) ? '🔇 静音旁观' : '🎙️ 参与发言'),
                    selected: muted.contains(c.id),
                    onSelected: (v) => setState(() =>
                        v ? muted.add(c.id) : muted.remove(c.id)),
                  ),
              ]);
            }),
          ]),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () async {
            await widget.onSave(
              enabled: enabled,
              memberCharacterIds: members.toList(),
              turnPolicy: policy,
              mutedCharacterIds: muted.toList(),
            );
            if (context.mounted) {
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('群聊剧场配置已保存')));
            }
          },
          child: const Text('保存群聊配置'),
        ),
      ],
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
  });

  final GroupTheaterConfig config;
  final Set<String> selectedMentionIds;
  final Color accentColor;
  final ValueChanged<String> onToggleMention;
  final VoidCallback onOpenGroupSettings;
  final VoidCallback onTriggerDirectorTurn;
  final bool isGenerating;

  @override
  Widget build(BuildContext context) {
    if (!config.isGroupActive) return const SizedBox.shrink();
    final t = context.tavernTokens;
    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: t.surfaceGlass,
        border: Border(bottom: BorderSide(color: t.glassBorder)),
      ),
      child: Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          decoration: BoxDecoration(
            color: accentColor.withOpacityCompat(.15),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Text('群聊 · ${config.turnPolicy.label}',
              style: TextStyle(color: accentColor, fontSize: 12)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: config.members.length,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final m = config.members[i];
              final selected = selectedMentionIds.contains(m.id);
              return ActionChip(
                label: Text('${m.name} ${m.isMuted ? '🔇' : selected ? '@点名中' : ''}'),
                side: BorderSide(color: selected ? accentColor : t.glassBorder),
                backgroundColor: selected ? accentColor.withOpacityCompat(.18) : null,
                onPressed: () => onToggleMention(m.id),
              );
            },
          ),
        ),
        IconButton(
          tooltip: '让 TA 接话',
          onPressed: isGenerating ? null : onTriggerDirectorTurn,
          icon: const Icon(Icons.record_voice_over_rounded),
        ),
        IconButton(
          tooltip: '编排席位',
          onPressed: onOpenGroupSettings,
          icon: const Icon(Icons.tune_rounded),
        ),
      ]),
    );
  }
}