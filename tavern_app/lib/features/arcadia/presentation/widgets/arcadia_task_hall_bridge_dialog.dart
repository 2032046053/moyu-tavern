import 'package:flutter/material.dart';

import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/arcadia_models.dart';

/// 从「任务大厅」一键接取任务到「阿卡狄亚终端」的联动弹窗：
/// - 绑定目标阿卡狄亚真实剧情人物；
/// - 预览并自由增删任务完成后的属性变化（好感/金钱/人物概览属性/技能/效果/身体/纹身/改造/物品）；
/// - 确认后写入阿卡狄亚委托并同步注入正文上下文，完成结算即直接修改人物属性。
class ArcadiaAcceptTaskHallDialog extends StatefulWidget {
  const ArcadiaAcceptTaskHallDialog({
    super.key,
    required this.characterId,
    required this.taskId,
    required this.title,
    required this.category,
    required this.kind,
    required this.content,
    required this.accentColor,
    this.initialCharactersOverride,
  });

  final String characterId;
  final String taskId;
  final String title;
  final String category;
  final String kind;
  final String content;
  final Color accentColor;
  final List<ArcadiaRoleCharacter>? initialCharactersOverride;

  @override
  State<ArcadiaAcceptTaskHallDialog> createState() =>
      _ArcadiaAcceptTaskHallDialogState();
}

class _ArcadiaAcceptTaskHallDialogState
    extends State<ArcadiaAcceptTaskHallDialog> {
  bool _loadingChars = true;
  bool _submitting = false;
  String? _error;

  List<ArcadiaRoleCharacter> _characters = const <ArcadiaRoleCharacter>[];
  String _selectedRoleCharId = '';
  String _rank = 'C';
  late final TextEditingController _dilongCtrl =
      TextEditingController(text: '80');
  late List<ArcadiaQuestRewardEffect> _effects = _suggestInitialEffects();

  @override
  void initState() {
    super.initState();
    if (widget.initialCharactersOverride != null) {
      _characters = widget.initialCharactersOverride!;
      _pickDefaultChar();
      _loadingChars = false;
    } else {
      _loadArcadiaCharacters();
    }
  }

  @override
  void dispose() {
    _dilongCtrl.dispose();
    super.dispose();
  }

  void _pickDefaultChar() {
    if (_characters.isEmpty) return;
    final nonProtag = _characters
        .where((c) => c.role != 'protagonist')
        .cast<ArcadiaRoleCharacter?>()
        .firstOrNull;
    _selectedRoleCharId = (nonProtag ?? _characters.first).id;
  }

  List<ArcadiaQuestRewardEffect> _suggestInitialEffects() {
    final hay = '${widget.title} ${widget.category} ${widget.content}';
    final out = <ArcadiaQuestRewardEffect>[
      const ArcadiaQuestRewardEffect(
        id: 'ef_aff',
        type: 'affinity',
        delta: 8,
        label: '好感度 +8',
      ),
    ];
    if (hay.contains('露出') || hay.contains('羞耻') || hay.contains('公开')) {
      out.add(const ArcadiaQuestRewardEffect(
        id: 'ef_brave',
        type: 'attribute',
        name: '胆量',
        delta: 8,
        label: '胆量 +8',
      ));
      out.add(ArcadiaQuestRewardEffect(
        id: 'ef_state',
        type: 'effect',
        name: '暴露余韵',
        kind: '状态',
        duration: '本幕剧情',
        description: '完成「${widget.title}」后的紧张与兴奋余韵。',
        label: '效果「暴露余韵」',
      ));
    } else if (hay.contains('侍奉') || hay.contains('宠物') || hay.contains('调教')) {
      out.add(const ArcadiaQuestRewardEffect(
        id: 'ef_obey',
        type: 'attribute',
        name: '顺从度',
        delta: 10,
        label: '顺从度 +10',
      ));
      out.add(const ArcadiaQuestRewardEffect(
        id: 'ef_sk',
        type: 'skill',
        name: '侍奉与礼仪',
        category: '社交',
        level: '入门',
        delta: 20,
        label: '技能「侍奉与礼仪」+20%',
      ));
    } else if (hay.contains('纹身') || hay.contains('印记')) {
      out.add(ArcadiaQuestRewardEffect(
        id: 'ef_tat',
        type: 'tattoo',
        name: '${widget.title.substring(0, widget.title.length.clamp(0, 12))}印记',
        part: '锁骨/小腹',
        kind: '契约印记',
        label: '纹身「专属印记」',
      ));
    } else if (hay.contains('改造')) {
      out.add(const ArcadiaQuestRewardEffect(
        id: 'ef_mod',
        type: 'modification',
        name: '适应性强化改造',
        part: '全身',
        kind: '身体改造',
        state: '已生效',
        label: '改造「适应性强化」',
      ));
    } else {
      out.add(const ArcadiaQuestRewardEffect(
        id: 'ef_charm',
        type: 'attribute',
        name: '魅力',
        delta: 6,
        label: '魅力 +6',
      ));
      out.add(const ArcadiaQuestRewardEffect(
        id: 'ef_money',
        type: 'currency',
        delta: 100,
        label: '金钱 +100',
      ));
    }
    return out;
  }

  Future<void> _loadArcadiaCharacters() async {
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/arcadia/bootstrap?characterId=${Uri.encodeQueryComponent(widget.characterId.trim())}',
      );
      if (!mounted) return;
      final st = res['state'] is Map
          ? ArcadiaSessionState.fromJson(
              Map<String, dynamic>.from(res['state'] as Map),
            )
          : const ArcadiaSessionState();
      setState(() {
        _characters = st.characters;
        _pickDefaultChar();
        _loadingChars = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingChars = false;
        _error = '加载阿卡狄亚人物列表失败：$e';
      });
    }
  }

  Future<void> _addCustomEffect() async {
    final added = await showDialog<ArcadiaQuestRewardEffect>(
      context: context,
      builder: (_) => const ArcadiaRewardEffectEditorDialog(),
    );
    if (added != null && mounted) {
      setState(() => _effects = <ArcadiaQuestRewardEffect>[..._effects, added]);
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/arcadia/quests/accept-from-hall',
        <String, dynamic>{
          'characterId': widget.characterId.trim(),
          'targetRoleCharId': _selectedRoleCharId,
          'taskId': widget.taskId,
          'title': widget.title,
          'category': widget.category,
          'kind': widget.kind,
          'content': widget.content,
          'rank': _rank,
          'rewardDilong':
              (int.tryParse(_dilongCtrl.text.trim()) ?? 80).clamp(0, 500),
          'rewardEffects': _effects.map((e) => e.toJson()).toList(),
        },
      );
      if (!mounted) return;
      Navigator.of(context).pop(res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '接取任务失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.explore_outlined, size: 18, color: widget.accentColor),
          const SizedBox(width: 6),
          const Expanded(
            child: Text(
              '接取到阿卡狄亚终端（完成后修改人物属性）',
              style: TextStyle(fontSize: 14.2, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '《${widget.title}》 · ${widget.category}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 10),
              if (_loadingChars)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (_characters.isNotEmpty)
                DropdownButtonFormField<String>(
                  key: const Key('task_accept_target_char_dropdown'),
                  initialValue: _selectedRoleCharId.isNotEmpty
                      ? _selectedRoleCharId
                      : _characters.first.id,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '绑定目标人物',
                    isDense: true,
                  ),
                  items: _characters
                      .map(
                        (c) => DropdownMenuItem<String>(
                          value: c.id,
                          child: Text(
                            '${c.name}${c.relation.isNotEmpty ? ' · ${c.relation}' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedRoleCharId = v);
                  },
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _rank,
                      isDense: true,
                      isExpanded: true,
                      decoration: const InputDecoration(
                          labelText: '任务评级', isDense: true),
                      items: kArcadiaQuestRanks
                          .map((r) =>
                              DropdownMenuItem(value: r, child: Text('$r 级')))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _rank = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _dilongCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '奖励狄隆',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(
                    '完成后人物属性变化 (${_effects.length})',
                    style: TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w700,
                      color: widget.accentColor,
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    onPressed: _addCustomEffect,
                    icon: const Icon(Icons.add_rounded, size: 15),
                    label:
                        const Text('添加属性变化', style: TextStyle(fontSize: 11.4)),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (_effects.isEmpty)
                Text(
                  '未配置人物属性变化，点击上方「添加属性变化」可配置好感/属性/技能/效果/纹身/改造。',
                  style:
                      TextStyle(fontSize: 11.2, color: tokens.secondaryText),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _effects.map((ef) {
                    return InputChip(
                      label: Text(
                        ef.displayLabel,
                        style: const TextStyle(fontSize: 11.2),
                      ),
                      onDeleted: () => setState(
                        () => _effects =
                            _effects.where((x) => x.id != ef.id).toList(),
                      ),
                    );
                  }).toList(),
                ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style:
                      const TextStyle(fontSize: 11.4, color: Color(0xFFF87171)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const Key('task_accept_confirm_btn'),
          style: FilledButton.styleFrom(backgroundColor: widget.accentColor),
          onPressed: _submitting || _loadingChars ? null : _submit,
          icon: const Icon(Icons.check_circle_outline_rounded, size: 15),
          label: Text(_submitting ? '接取中…' : '确认接取'),
        ),
      ],
    );
  }
}

/// 通用的「单条任务奖励属性变化」编辑弹窗（可用于任务大厅接取与阿卡狄亚手动新建委托）。
class ArcadiaRewardEffectEditorDialog extends StatefulWidget {
  const ArcadiaRewardEffectEditorDialog({super.key});

  @override
  State<ArcadiaRewardEffectEditorDialog> createState() =>
      _ArcadiaRewardEffectEditorDialogState();
}

class _ArcadiaRewardEffectEditorDialogState
    extends State<ArcadiaRewardEffectEditorDialog> {
  String _type = 'attribute';
  final _name = TextEditingController(text: '魅力');
  final _delta = TextEditingController(text: '10');
  final _part = TextEditingController(text: '全身');
  final _desc = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _delta.dispose();
    _part.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final needName = _type != 'affinity' && _type != 'currency';
    final needDelta = _type == 'affinity' ||
        _type == 'currency' ||
        _type == 'attribute' ||
        _type == 'skill';
    final needPart =
        _type == 'body' || _type == 'tattoo' || _type == 'modification';
    return AlertDialog(
      title: const Text('添加任务属性结算项', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 370,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _type,
                isDense: true,
                decoration:
                    const InputDecoration(labelText: '变化类型', isDense: true),
                items: const [
                  DropdownMenuItem(value: 'affinity', child: Text('好感度增减')),
                  DropdownMenuItem(value: 'currency', child: Text('金钱增减')),
                  DropdownMenuItem(
                      value: 'attribute', child: Text('人物概览属性（魅力/胆量/顺从度等）')),
                  DropdownMenuItem(value: 'skill', child: Text('习得/提升技能')),
                  DropdownMenuItem(value: 'effect', child: Text('赋予状态效果')),
                  DropdownMenuItem(value: 'body', child: Text('更新身体状态/部位')),
                  DropdownMenuItem(value: 'tattoo', child: Text('铭刻纹身/印记')),
                  DropdownMenuItem(value: 'modification', child: Text('身体/深度改造')),
                  DropdownMenuItem(value: 'item', child: Text('发放奖励物品')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() {
                    _type = v;
                    if (v == 'attribute') _name.text = '魅力';
                    if (v == 'skill') _name.text = '交涉';
                    if (v == 'effect') _name.text = '士气高昂';
                    if (v == 'tattoo') _name.text = '星辉契约印';
                    if (v == 'modification') _name.text = '感官强化';
                    if (v == 'item') _name.text = '阿卡狄亚勋章';
                  });
                },
              ),
              if (needName) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _name,
                  decoration:
                      const InputDecoration(labelText: '名称', isDense: true),
                ),
              ],
              if (needDelta) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _delta,
                  keyboardType: const TextInputType.numberWithOptions(
                      signed: true),
                  decoration: const InputDecoration(
                    labelText: '变化数值（支持正负，如 +10 或 -5）',
                    isDense: true,
                  ),
                ),
              ],
              if (needPart) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _part,
                  decoration:
                      const InputDecoration(labelText: '对应部位', isDense: true),
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: _desc,
                decoration: const InputDecoration(
                    labelText: '效果或状态说明（可选）', isDense: true),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final n = _name.text.trim();
            if (needName && n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaQuestRewardEffect(
                id: 'qef_${DateTime.now().millisecondsSinceEpoch}',
                type: _type,
                name: n,
                delta: int.tryParse(_delta.text.trim()) ?? 0,
                part: _part.text.trim(),
                state: _desc.text.trim().isNotEmpty ? _desc.text.trim() : '已生效',
                description: _desc.text.trim(),
              ),
            );
          },
          child: const Text('添加'),
        ),
      ],
    );
  }
}
