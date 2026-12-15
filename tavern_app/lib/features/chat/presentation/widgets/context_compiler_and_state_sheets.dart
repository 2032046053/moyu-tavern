import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/layout/tavern_adaptive_metrics.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';
import '../../domain/chat_studio_models.dart';

Future<void> showContextCompilerDialog({
  required BuildContext context,
  required String characterName,
  required Color accentColor,
  required Future<CompiledPromptAst> Function({
    int? simulateLimitTokens,
    ContextCompilerConfig? previewConfig,
  }) onCompile,
  required Future<CompiledPromptAst> Function(ContextCompilerConfig config)
      onSaveConfig,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ContextCompilerDialog(
      characterName: characterName,
      accentColor: accentColor,
      onCompile: onCompile,
      onSaveConfig: onSaveConfig,
    ),
  );
}

Future<void> showStoryStateStudioDialog({
  required BuildContext context,
  required String characterName,
  required Color accentColor,
  required Future<StoryStateModel> Function() onFetchState,
  required Future<StoryStateModel> Function(Map<String, dynamic> patch)
      onUpdateState,
  required Future<StoryStateModel> Function(int targetVersion)
      onRollbackVersion,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _StoryStateDialog(
      characterName: characterName,
      accentColor: accentColor,
      onFetchState: onFetchState,
      onUpdateState: onUpdateState,
      onRollbackVersion: onRollbackVersion,
    ),
  );
}

class StoryStateDiffBadge extends StatelessWidget {
  const StoryStateDiffBadge({
    super.key,
    required this.diffs,
    required this.accentColor,
    this.onTap,
  });

  final List<StoryStateDiffItem> diffs;
  final Color accentColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (diffs.isEmpty) return const SizedBox.shrink();
    final shown = diffs.take(2).map((e) => e.summary).join(' · ');
    final more = diffs.length > 2 ? '  +${diffs.length - 2} 项' : '';
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              accentColor.withOpacityCompat(.22),
              accentColor.withOpacityCompat(.08),
            ],
          ),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: accentColor.withOpacityCompat(.35)),
        ),
        child: Text(
          '✨ $shown$more',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: accentColor, fontSize: 12),
        ),
      ),
    );
  }
}

class _ContextCompilerDialog extends StatefulWidget {
  const _ContextCompilerDialog({
    required this.characterName,
    required this.accentColor,
    required this.onCompile,
    required this.onSaveConfig,
  });

  final String characterName;
  final Color accentColor;
  final Future<CompiledPromptAst> Function({
    int? simulateLimitTokens,
    ContextCompilerConfig? previewConfig,
  }) onCompile;
  final Future<CompiledPromptAst> Function(ContextCompilerConfig config)
      onSaveConfig;

  @override
  State<_ContextCompilerDialog> createState() => _ContextCompilerDialogState();
}

class _ContextCompilerDialogState extends State<_ContextCompilerDialog> {
  ContextCompilerConfig _config = const ContextCompilerConfig();
  CompiledPromptAst? _ast;
  bool _loading = true;
  bool _noteExpanded = true;
  int _limit = 131072;
  final _noteController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  ContextCompilerConfig _makeConfig({
    Set<String>? excluded,
    Set<String>? locked,
    String? note,
    int? depth,
  }) {
    return ContextCompilerConfig(
      excludedBlockIds: (excluded ?? _configSafeExcluded).toList(),
      lockedBlockIds: (locked ?? _configSafeLocked).toList(),
      authorNote: note ?? (_noteController.text),
      authorNoteDepth: depth ?? _depth,
      budgetRatios: _budgetRatios,
    );
  }

  Set<String> get _configSafeExcluded => _config.excludedBlockIds.toSet();
  Set<String> get _configSafeLocked => _config.lockedBlockIds.toSet();
  Map<String, double> get _budgetRatios => _config.budgetRatios;
  int get _depth => _config.authorNoteDepth;

  Future<void> _load() async {
    setState(() => _loading = true);
    final result = await widget.onCompile(
      simulateLimitTokens: _limit,
      previewConfig: _config,
    );
    if (!mounted) return;
    setState(() {
      _ast = result;
      _loading = false;
      _noteController.text = result.config.authorNote;
    });
  }

  void _toggleBlock(CompiledPromptBlock block, bool lock) {
    final values = lock ? _configSafeLocked : _configSafeExcluded;
    if (values.contains(block.blockId)) {
      values.remove(block.blockId);
    } else {
      values.add(block.blockId);
    }
    setState(() {
      _config = _makeConfig(
        excluded: lock ? _configSafeExcluded : values,
        locked: lock ? values : _configSafeLocked,
      );
    });
    _load();
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;
    return TavernAdaptiveDialogShell(
      preferredMaxWidth: 1020,
      preferredMaxHeight: 840,
      backgroundColor: t.scaffoldBg,
      child: Column(
        children: [
            _Header(
              title: '上下文编译器 · Token 预算工作台',
              subtitle: widget.characterName,
              accent: widget.accentColor,
              onRefresh: _load,
              onClose: () => Navigator.of(context).pop(),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _WindowChips(
                            selected: _limit,
                            accent: widget.accentColor,
                            onSelected: (v) {
                              setState(() => _limit = v);
                              _load();
                            },
                          ),
                          if (_ast != null) _BudgetView(ast: _ast!, accent: widget.accentColor),
                          const SizedBox(height: 14),
                          _AuthorNoteCard(
                            expanded: _noteExpanded,
                            controller: _noteController,
                            depth: _depth,
                            accent: widget.accentColor,
                            onExpand: () =>
                                setState(() => _noteExpanded = !_noteExpanded),
                            onChanged: (value) {
                              _config = _makeConfig(note: value);
                            },
                            onDepth: (value) {
                              setState(() {
                                _config = _makeConfig(depth: value.round());
                              });
                              _load();
                            },
                          ),
                          const SizedBox(height: 18),
                          Text('Prompt AST 分块',
                              style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 8),
                          ...(_ast?.blocks ?? const <CompiledPromptBlock>[])
                              .map((b) => _BlockCard(
                                    block: b,
                                    accent: widget.accentColor,
                                    locked: _configSafeLocked.contains(b.blockId),
                                    excluded:
                                        _configSafeExcluded.contains(b.blockId),
                                    onLock: b.canLock
                                        ? () => _toggleBlock(b, true)
                                        : null,
                                    onExclude: b.canExclude
                                        ? () => _toggleBlock(b, false)
                                        : null,
                                  )),
                        ],
                      ),
                    ),
            ),
            _BottomBar(
              accent: widget.accentColor,
              onReset: () {
                setState(() {
                  _config = ContextCompilerConfig(
                    excludedBlockIds: const <String>[],
                    lockedBlockIds: const <String>[],
                    authorNote: '',
                    authorNoteDepth: 2,
                    budgetRatios: _budgetRatios,
                  );
                  _noteController.clear();
                });
                _load();
              },
              onSave: () async {
                await widget.onSaveConfig(_config);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已保存并应用到本会话')),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.onRefresh,
    required this.onClose,
  });

  final String title;
  final String subtitle;
  final Color accent;
  final VoidCallback onRefresh;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        border: Border(bottom: BorderSide(color: t.glassBorder)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleLarge),
                Text(subtitle, style: TextStyle(color: t.secondaryText)),
              ],
            ),
          ),
          IconButton(onPressed: onRefresh, icon: Icon(Icons.refresh, color: accent)),
          IconButton(onPressed: onClose, icon: const Icon(Icons.close)),
        ],
      ),
    );
  }
}

class _WindowChips extends StatelessWidget {
  const _WindowChips(
      {required this.selected, required this.accent, required this.onSelected});
  final int selected;
  final Color accent;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final values = <int, String>{
      32768: '32K',
      131072: '128K',
      200000: '200K',
      1048576: '1M',
    };
    return Wrap(
      spacing: 8,
      children: values.entries
          .map((e) => ChoiceChip(
                label: Text(e.value),
                selected: selected == e.key,
                selectedColor: accent.withOpacityCompat(.25),
                onSelected: (_) => onSelected(e.key),
              ))
          .toList(),
    );
  }
}

class _BudgetView extends StatelessWidget {
  const _BudgetView({required this.ast, required this.accent});
  final CompiledPromptAst ast;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;
    final colors = [
      accent,
      t.dialogueAccent,
      t.secondaryAccent,
      Colors.teal,
      Colors.orange,
      Colors.pink,
      Colors.indigo,
      Colors.green,
      Colors.cyan,
    ];
    final entries = ast.categoryBreakdown.entries.toList();
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.surfaceGlass,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${ast.usedTokens} / ${ast.targetLimitTokens} tokens',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              Text('已排除 ${ast.excludedTokens} · 已截断 ${ast.droppedTokens}',
                  style: TextStyle(color: t.secondaryText, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 14,
              child: Row(
                children: entries.asMap().entries.map((entry) {
                  final value = (entry.value.value as num).toDouble();
                  return Flexible(
                    flex: value <= 0 ? 1 : value.round(),
                    child: Container(color: colors[entry.key % colors.length]),
                  );
                }).toList(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: entries.asMap().entries
                .map((e) => Text(
                      '${e.value.key} ${(e.value.value as num).round()}',
                      style: TextStyle(
                          color: colors[e.key % colors.length], fontSize: 11),
                    ))
                .toList(),
          ),
        ],
      ),
    );
  }
}

class _AuthorNoteCard extends StatelessWidget {
  const _AuthorNoteCard({
    required this.expanded,
    required this.controller,
    required this.depth,
    required this.accent,
    required this.onExpand,
    required this.onChanged,
    required this.onDepth,
  });

  final bool expanded;
  final TextEditingController controller;
  final int depth;
  final Color accent;
  final VoidCallback onExpand;
  final ValueChanged<String> onChanged;
  final ValueChanged<double> onDepth;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        children: [
          ListTile(
            title: const Text('导演补充指令'),
            trailing: IconButton(
                onPressed: onExpand,
                icon: Icon(expanded ? Icons.expand_less : Icons.expand_more)),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Column(
                children: [
                  TextField(
                    controller: controller,
                    minLines: 2,
                    maxLines: 5,
                    onChanged: onChanged,
                    decoration: const InputDecoration(
                      hintText: '告诉编译器本轮最重要的叙事重点……',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  Row(
                    children: [
                      const Text('插入深度'),
                      Expanded(
                        child: Slider(
                          value: depth.toDouble(),
                          min: 0,
                          max: 12,
                          divisions: 12,
                          activeColor: accent,
                          label: '$depth',
                          onChanged: onDepth,
                        ),
                      ),
                      Text('$depth'),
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

class _BlockCard extends StatefulWidget {
  const _BlockCard({
    required this.block,
    required this.accent,
    required this.locked,
    required this.excluded,
    required this.onLock,
    required this.onExclude,
  });

  final CompiledPromptBlock block;
  final Color accent;
  final bool locked;
  final bool excluded;
  final VoidCallback? onLock;
  final VoidCallback? onExclude;

  @override
  State<_BlockCard> createState() => _BlockCardState();
}

class _BlockCardState extends State<_BlockCard> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final b = widget.block;
    final t = context.tavernTokens;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _Badge(text: b.sourceType, color: widget.accent),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(b.title,
                        style: const TextStyle(fontWeight: FontWeight.w600))),
                Text('${b.tokenCount} t', style: TextStyle(color: t.secondaryText)),
              ],
            ),
            const SizedBox(height: 5),
            Text('${b.role} · 优先级 ${b.priority}',
                style: TextStyle(color: t.secondaryText, fontSize: 12)),
            Wrap(
              spacing: 6,
              children: [
                if (b.locked || widget.locked)
                  const _Badge(text: '已锁定', color: Colors.amber),
                if (b.excluded || widget.excluded)
                  const _Badge(text: '本轮排除', color: Colors.redAccent),
                if (b.truncated)
                  const _Badge(text: '超预算被截断', color: Colors.orange),
              ],
            ),
            if (open)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(b.preview.length > 260
                    ? '${b.preview.substring(0, 260)}…'
                    : b.preview),
              ),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: () => setState(() => open = !open),
                  icon: Icon(open ? Icons.visibility_off : Icons.visibility),
                  label: Text(open ? '收起' : '预览'),
                ),
                TextButton(
                  onPressed: widget.onLock,
                  child: Text(widget.locked ? '解锁' : '锁定'),
                ),
                TextButton(
                  onPressed: widget.onExclude,
                  child: Text(widget.excluded ? '恢复' : '本轮排除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withOpacityCompat(.16),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text, style: TextStyle(color: color, fontSize: 11)),
      );
}

class _BottomBar extends StatelessWidget {
  const _BottomBar(
      {required this.accent, required this.onReset, required this.onSave});
  final Color accent;
  final VoidCallback onReset;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(onPressed: onReset, child: const Text('恢复默认全开')),
            FilledButton.icon(
              onPressed: onSave,
              style: FilledButton.styleFrom(backgroundColor: accent),
              icon: const Icon(Icons.check),
              label: const Text('保存并应用到本会话'),
            ),
          ],
        ),
      );
}

class _StoryStateDialog extends StatefulWidget {
  const _StoryStateDialog({
    required this.characterName,
    required this.accentColor,
    required this.onFetchState,
    required this.onUpdateState,
    required this.onRollbackVersion,
  });

  final String characterName;
  final Color accentColor;
  final Future<StoryStateModel> Function() onFetchState;
  final Future<StoryStateModel> Function(Map<String, dynamic> patch)
      onUpdateState;
  final Future<StoryStateModel> Function(int targetVersion)
      onRollbackVersion;

  @override
  State<_StoryStateDialog> createState() => _StoryStateDialogState();
}

class _StoryStateDialogState extends State<_StoryStateDialog> {
  StoryStateModel? state;
  bool loading = true;
  int tab = 0;
  late bool enabled;
  late bool autoExtract;
  late int affinity;
  late int trust;
  late int stamina;
  late int gold;
  late String location;
  late String timeOfDay;
  late String relationshipStage;
  late String condition;
  late List<String> inventory;
  late List<String> quests;
  late Map<String, dynamic> custom;
  final _item = TextEditingController();
  final _quest = TextEditingController();
  final _key = TextEditingController();
  final _value = TextEditingController();

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    final result = await widget.onFetchState();
    if (!mounted) return;
    _apply(result);
  }

  void _apply(StoryStateModel s) {
    state = s;
    enabled = s.enabled;
    autoExtract = s.autoExtract;
    affinity = s.affinity;
    trust = s.trust;
    stamina = s.stamina;
    gold = s.gold;
    location = s.location;
    timeOfDay = s.timeOfDay;
    relationshipStage = s.relationshipStage;
    condition = s.condition;
    inventory = List<String>.from(s.inventory);
    quests = List<String>.from(s.activeQuests);
    custom = Map<String, dynamic>.from(s.custom);
    setState(() => loading = false);
  }

  Future<void> _save() async {
    final result = await widget.onUpdateState({
      'enabled': enabled,
      'autoExtract': autoExtract,
      'affinity': affinity,
      'trust': trust,
      'stamina': stamina,
      'gold': gold,
      'location': location,
      'timeOfDay': timeOfDay,
      'relationshipStage': relationshipStage,
      'condition': condition,
      'inventory': inventory,
      'activeQuests': quests,
      'custom': custom,
    });
    if (!mounted) return;
    _apply(result);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已更新至 v${result.version}')));
  }

  @override
  void dispose() {
    _item.dispose();
    _quest.dispose();
    _key.dispose();
    _value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tavernTokens;
    return DefaultTabController(
      length: 2,
      child: TavernAdaptiveDialogShell(
        preferredMaxWidth: 960,
        preferredMaxHeight: 820,
        backgroundColor: t.scaffoldBg,
        child: loading
            ? const SizedBox(
                height: 240,
                child: Center(child: CircularProgressIndicator()),
              )
            : Column(
                  children: [
                    _Header(
                      title: '剧情状态档案 · ${widget.characterName}',
                      subtitle: 'v${state!.version}',
                      accent: widget.accentColor,
                      onRefresh: _fetch,
                      onClose: () => Navigator.pop(context),
                    ),
                    _SwitchRow(
                      enabled: enabled,
                      autoExtract: autoExtract,
                      onEnabled: (v) => setState(() => enabled = v),
                      onAuto: (v) => setState(() => autoExtract = v),
                    ),
                    TabBar(
                      tabs: [
                        const Tab(text: '当前变量档案'),
                        Tab(text: '版本变更历史（${state!.history.length}）'),
                      ],
                      onTap: (v) => setState(() => tab = v),
                    ),
                    Expanded(
                      child: tab == 0
                          ? _ProfileView(
                              state: state!,
                              accent: widget.accentColor,
                              affinity: affinity,
                              trust: trust,
                              stamina: stamina,
                              gold: gold,
                              location: location,
                              timeOfDay: timeOfDay,
                              relationshipStage: relationshipStage,
                              condition: condition,
                              inventory: inventory,
                              quests: quests,
                              custom: custom,
                              item: _item,
                              quest: _quest,
                              keyController: _key,
                              valueController: _value,
                              onNumber: (name, value) => setState(() {
                                if (name == 'affinity') affinity = value;
                                if (name == 'trust') trust = value;
                                if (name == 'stamina') stamina = value;
                                if (name == 'gold') gold = value;
                              }),
                              onText: (name, value) => setState(() {
                                if (name == 'location') location = value;
                                if (name == 'timeOfDay') timeOfDay = value;
                                if (name == 'relationshipStage') {
                                  relationshipStage = value;
                                }
                                if (name == 'condition') condition = value;
                              }),
                              onSave: _save,
                            )
                          : _HistoryView(
                              entries: state!.history,
                              accent: widget.accentColor,
                              onRollback: (v) async {
                                final result =
                                    await widget.onRollbackVersion(v);
                                if (!mounted) return;
                                _apply(result);
                              },
                            ),
                    ),
                  ],
                ),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.enabled,
    required this.autoExtract,
    required this.onEnabled,
    required this.onAuto,
  });
  final bool enabled;
  final bool autoExtract;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<bool> onAuto;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: Wrap(
          spacing: 20,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              const Text('注入剧情上下文'),
              Switch.adaptive(value: enabled, onChanged: onEnabled),
            ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              const Text('AI 自动更新变量'),
              Switch.adaptive(value: autoExtract, onChanged: onAuto),
            ]),
          ],
        ),
      );
}

class _ProfileView extends StatelessWidget {
  const _ProfileView({
    required this.state,
    required this.accent,
    required this.affinity,
    required this.trust,
    required this.stamina,
    required this.gold,
    required this.location,
    required this.timeOfDay,
    required this.relationshipStage,
    required this.condition,
    required this.inventory,
    required this.quests,
    required this.custom,
    required this.item,
    required this.quest,
    required this.keyController,
    required this.valueController,
    required this.onNumber,
    required this.onText,
    required this.onSave,
  });

  final StoryStateModel state;
  final Color accent;
  final int affinity, trust, stamina, gold;
  final String location, timeOfDay, relationshipStage, condition;
  final List<String> inventory, quests;
  final Map<String, dynamic> custom;
  final TextEditingController item, quest, keyController, valueController;
  final void Function(String, int) onNumber;
  final void Function(String, String) onText;
  final VoidCallback onSave;

  Widget _field(String label, String value, String name) => TextFormField(
        initialValue: value,
        onChanged: (v) => onText(name, v),
        decoration: InputDecoration(labelText: label),
      );

  Widget _meter(String label, int value, String name) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [Text(label), const Spacer(), Text('$value')]),
          Slider(
            value: value.clamp(0, 100).toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            activeColor: accent,
            onChanged: (v) => onNumber(name, v.round()),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentW = constraints.maxWidth.isFinite
            ? constraints.maxWidth - 36
            : MediaQuery.sizeOf(context).width - 72;
        final twoCols = contentW >= 540;
        final meterW = twoCols ? (contentW - 16) / 2 : contentW;
        final fieldW = contentW >= 460 ? 210.0 : contentW;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                SizedBox(
                  width: meterW.clamp(160.0, 480.0),
                  child: _meter('羁绊好感', affinity, 'affinity'),
                ),
                SizedBox(
                  width: meterW.clamp(160.0, 480.0),
                  child: _meter('信任度', trust, 'trust'),
                ),
                SizedBox(
                  width: meterW.clamp(160.0, 480.0),
                  child: _meter('精力体力', stamina, 'stamina'),
                ),
                SizedBox(
                  width: meterW.clamp(160.0, 480.0),
                  child: _meter('持有资金', gold, 'gold'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 14,
              runSpacing: 8,
              children: [
                SizedBox(width: fieldW.clamp(160.0, 480.0), child: _field('当前地点', location, 'location')),
                SizedBox(width: fieldW.clamp(160.0, 480.0), child: _field('时间段', timeOfDay, 'timeOfDay')),
                SizedBox(width: fieldW.clamp(160.0, 480.0), child: _field('关系阶段', relationshipStage, 'relationshipStage')),
                SizedBox(width: fieldW.clamp(160.0, 480.0), child: _field('身体/心境状态', condition, 'condition')),
              ],
            ),
        _TagSection(
          title: '持有道具',
          values: inventory,
          controller: item,
          hint: '新增道具',
          onAdd: (v) => inventory.add(v),
          onRemove: (v) => inventory.remove(v),
        ),
        _TagSection(
          title: '活跃任务 / 线索',
          values: quests,
          controller: quest,
          hint: '新增任务',
          onAdd: (v) => quests.add(v),
          onRemove: (v) => quests.remove(v),
          checkable: true,
        ),
        const SizedBox(height: 10),
        Text('自定义剧情变量', style: Theme.of(context).textTheme.titleMedium),
        Row(children: [
          Expanded(child: TextField(controller: keyController, decoration: const InputDecoration(hintText: '键'))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: valueController, decoration: const InputDecoration(hintText: '值'))),
          IconButton(
            onPressed: () {
              if (keyController.text.trim().isEmpty) return;
              custom[keyController.text.trim()] = valueController.text.trim();
              keyController.clear();
              valueController.clear();
              (context as Element).markNeedsBuild();
            },
            icon: Icon(Icons.add, color: accent),
          ),
        ]),
        Wrap(
          spacing: 8,
          children: custom.entries
              .map((e) => InputChip(
                    label: Text('${e.key} = ${e.value}'),
                    onDeleted: () {
                      custom.remove(e.key);
                      (context as Element).markNeedsBuild();
                    },
                  ))
              .toList(),
        ),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: onSave,
            style: FilledButton.styleFrom(backgroundColor: accent),
            icon: const Icon(Icons.save),
            label: const Text('保存变量变更'),
          ),
        ),
          ]),
        );
      },
    );
  }
}

class _TagSection extends StatelessWidget {
  const _TagSection({
    required this.title,
    required this.values,
    required this.controller,
    required this.hint,
    required this.onAdd,
    required this.onRemove,
    this.checkable = false,
  });

  final String title;
  final List<String> values;
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onAdd;
  final ValueChanged<String> onRemove;
  final bool checkable;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 14),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          Wrap(
            spacing: 6,
            children: values
                .map((v) => FilterChip(
                      label: Text(v),
                      selected: false,
                      onSelected: checkable ? (_) => onRemove(v) : null,
                      onDeleted: checkable ? null : () => onRemove(v),
                    ))
                .toList(),
          ),
          Row(children: [
            Expanded(
              child: TextField(
                controller: controller,
                onSubmitted: (v) {
                  if (v.trim().isNotEmpty) {
                    onAdd(v.trim());
                    controller.clear();
                  }
                },
                decoration: InputDecoration(hintText: hint),
              ),
            ),
            IconButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  onAdd(controller.text.trim());
                  controller.clear();
                }
              },
              icon: const Icon(Icons.add),
            ),
          ]),
        ],
      );
}

class _HistoryView extends StatelessWidget {
  const _HistoryView(
      {required this.entries, required this.accent, required this.onRollback});
  final List<StoryStateHistoryEntry> entries;
  final Color accent;
  final ValueChanged<int> onRollback;

  @override
  Widget build(BuildContext context) => ListView.builder(
        padding: const EdgeInsets.all(18),
        itemCount: entries.length,
        itemBuilder: (_, i) {
          final e = entries[entries.length - i - 1];
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Badge(text: 'v${e.version}', color: accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.source, style: const TextStyle(fontWeight: FontWeight.bold)),
                        Text(e.note),
                        Wrap(
                          spacing: 5,
                          children: e.diff
                              .map((d) => _Badge(text: d.summary, color: accent))
                              .toList(),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => onRollback(e.version),
                    child: const Text('回溯至此版本'),
                  ),
                ],
              ),
            ),
          );
        },
      );
}