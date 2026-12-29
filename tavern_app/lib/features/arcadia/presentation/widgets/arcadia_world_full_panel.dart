import 'package:flutter/material.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../domain/arcadia_models.dart';

/// 阿卡狄亚全量世界观面板：
/// 不再局限于“当前场景切片”，完整呈现整个世界的覆盖统计、世界全貌与核心规则、
/// 地点全图（支持一键切换当前位置）、各大势力组织，以及从世界书与记忆库全量识别出的词条与事件时间线。
class ArcadiaWorldFullPanel extends StatefulWidget {
  const ArcadiaWorldFullPanel({
    super.key,
    required this.world,
    required this.dayCtrl,
    required this.regionCtrl,
    required this.visCtrl,
    required this.weatherCtrl,
    required this.sceneCtrl,
    required this.panelBg,
    required this.borderCol,
    required this.roseColor,
    required this.syncingDb,
    required this.onSaveWorld,
    required this.onSyncFromDatabase,
    required this.onOpenAiSync,
  });

  final ArcadiaWorldState world;
  final TextEditingController dayCtrl;
  final TextEditingController regionCtrl;
  final TextEditingController visCtrl;
  final TextEditingController weatherCtrl;
  final TextEditingController sceneCtrl;
  final Color panelBg;
  final Color borderCol;
  final Color roseColor;
  final bool syncingDb;
  final ValueChanged<ArcadiaWorldState> onSaveWorld;
  final VoidCallback onSyncFromDatabase;
  final VoidCallback onOpenAiSync;

  @override
  State<ArcadiaWorldFullPanel> createState() => _ArcadiaWorldFullPanelState();
}

class _ArcadiaWorldFullPanelState extends State<ArcadiaWorldFullPanel> {
  static const List<(String id, String label)> _subTabs = [
    ('overview', '世界全貌'),
    ('locations', '地点全图'),
    ('factions', '势力组织'),
    ('lore', '世界词条'),
    ('scene', '当前场景'),
  ];

  String _subTab = 'overview';
  late final TextEditingController _worldNameCtrl =
      TextEditingController(text: widget.world.worldName);
  late final TextEditingController _eraCtrl =
      TextEditingController(text: widget.world.era);
  late final TextEditingController _overviewCtrl =
      TextEditingController(text: widget.world.overview);
  late final TextEditingController _rulesCtrl =
      TextEditingController(text: widget.world.coreRules.join('\n'));

  @override
  void didUpdateWidget(covariant ArcadiaWorldFullPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.world.worldName != widget.world.worldName) {
      _worldNameCtrl.text = widget.world.worldName;
    }
    if (oldWidget.world.era != widget.world.era) {
      _eraCtrl.text = widget.world.era;
    }
    if (oldWidget.world.overview != widget.world.overview) {
      _overviewCtrl.text = widget.world.overview;
    }
    final oldRules = oldWidget.world.coreRules.join('\n');
    final newRules = widget.world.coreRules.join('\n');
    if (oldRules != newRules) {
      _rulesCtrl.text = newRules;
    }
  }

  @override
  void dispose() {
    _worldNameCtrl.dispose();
    _eraCtrl.dispose();
    _overviewCtrl.dispose();
    _rulesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final w = widget.world;
    final cov = w.coverage;

    return Column(
      children: [
        // 顶部全量世界识别状态条（清晰展示已识别的整个世界书与记忆库覆盖范围）
        Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 7),
          decoration: BoxDecoration(
            color: widget.panelBg,
            border: Border(bottom: BorderSide(color: widget.borderCol)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(Icons.public_rounded, size: 15, color: widget.roseColor),
                  Text(
                    w.worldName.isNotEmpty ? w.worldName : '全量世界图谱',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('arcadia_world_scan_btn'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                    ),
                    onPressed:
                        widget.syncingDb ? null : widget.onSyncFromDatabase,
                    icon: widget.syncingDb
                        ? SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: widget.roseColor,
                            ),
                          )
                        : const Icon(Icons.radar_rounded, size: 14),
                    label: Text(
                      widget.syncingDb ? '全量扫描中…' : '全量扫描世界书与记忆库',
                      style: const TextStyle(fontSize: 11.2),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: widget.onOpenAiSync,
                    icon: Icon(Icons.auto_awesome_rounded,
                        size: 13, color: widget.roseColor),
                    label:
                        const Text('AI 补全世界', style: TextStyle(fontSize: 11.2)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // 识别覆盖统计胶囊（直观回答是否已识别整个世界）
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  _CoveragePill(
                    text: '世界书 ${cov.worldbookCount} 本 / ${cov.worldbookEntriesTotal} 词条',
                    color: widget.roseColor,
                  ),
                  _CoveragePill(
                    text: '已知地点 ${w.locations.length} 处',
                    color: const Color(0xFF38BDF8),
                  ),
                  _CoveragePill(
                    text: '势力组织 ${w.factions.length} 个',
                    color: const Color(0xFFC084FC),
                  ),
                  _CoveragePill(
                    text: '记忆库 ${cov.memoryEntriesTotal} 条',
                    color: const Color(0xFF34D399),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _subTabs.map((t) {
                    final active = _subTab == t.$1;
                    return Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: InkWell(
                        key: Key('arcadia_world_subtab_${t.$1}'),
                        onTap: () => setState(() => _subTab = t.$1),
                        child: Container(
                          padding: const EdgeInsets.only(bottom: 5),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: active
                                    ? widget.roseColor
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Text(
                            t.$2,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight:
                                  active ? FontWeight.w700 : FontWeight.w500,
                              color: active
                                  ? widget.roseColor
                                  : tokens.secondaryText,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _buildBody(context),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (_subTab) {
      case 'locations':
        return _buildLocationsTab(context);
      case 'factions':
        return _buildFactionsTab(context);
      case 'lore':
        return _buildLoreAndEventsTab(context);
      case 'scene':
        return _buildCurrentSceneTab(context);
      default:
        return _buildOverviewTab(context);
    }
  }

  Widget _buildOverviewTab(BuildContext context) {
    final tokens = context.tavernTokens;
    final w = widget.world;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // 摘要速览：当前所在切片 + 快速跳去编辑
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: widget.roseColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: widget.roseColor.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前所处场景切片：${w.dayLabel} · ${w.region}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    if (w.sceneDesc.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        w.sceneDesc,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.2,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _subTab = 'scene'),
                child: const Text('编辑当前切片', style: TextStyle(fontSize: 11.2)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _worldNameCtrl,
                decoration: const InputDecoration(
                    labelText: '世界名称 / 舞台名称', isDense: true),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _eraCtrl,
                decoration: const InputDecoration(
                    labelText: '时代背景 / 题材风格', isDense: true),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _overviewCtrl,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: '整个世界全貌与社会背景',
            hintText: '概括整个世界的格局、历史、地域风貌与背景设定…',
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _rulesCtrl,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: '世界核心规则 / 力量体系（每行一条）',
            hintText: '如货币体系、力量法则、社会禁忌或特殊设定…',
            isDense: true,
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: widget.roseColor),
          onPressed: () {
            final rules = _rulesCtrl.text
                .split('\n')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList();
            widget.onSaveWorld(
              w.copyWith(
                worldName: _worldNameCtrl.text.trim(),
                era: _eraCtrl.text.trim(),
                overview: _overviewCtrl.text.trim(),
                coreRules: rules,
              ),
            );
          },
          icon: const Icon(Icons.save_outlined, size: 16),
          label: const Text('保存世界全貌'),
        ),
      ],
    );
  }

  Widget _buildLocationsTab(BuildContext context) {
    final tokens = context.tavernTokens;
    final locs = widget.world.locations;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '整个世界已知地点 (${locs.length})',
              style: TextStyle(
                fontSize: 13.2,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editLocationDialog(),
              icon: const Icon(Icons.add_location_alt_outlined, size: 14),
              label: const Text('新增地点', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...locs.map((loc) {
          final isCur = loc.isCurrent || loc.name == widget.world.region;
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: widget.panelBg,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: isCur
                    ? widget.roseColor.withValues(alpha: 0.6)
                    : widget.borderCol,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      isCur ? Icons.my_location_rounded : Icons.place_outlined,
                      size: 15,
                      color: isCur ? widget.roseColor : tokens.secondaryText,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            loc.name,
                            style: TextStyle(
                              fontSize: 12.8,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          if (isCur)
                            _CoveragePill(text: '当前位置', color: widget.roseColor),
                          if (loc.kind.isNotEmpty)
                            _CoveragePill(
                                text: loc.kind, color: const Color(0xFF38BDF8)),
                        ],
                      ),
                    ),
                    if (!isCur)
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: () {
                          final nextLocs = locs
                              .map((x) => x.copyWith(isCurrent: x.id == loc.id))
                              .toList();
                          widget.regionCtrl.text = loc.name;
                          widget.onSaveWorld(
                            widget.world.copyWith(
                              region: loc.name,
                              locations: nextLocs,
                            ),
                          );
                        },
                        child: const Text('切换至此', style: TextStyle(fontSize: 11)),
                      ),
                    if (!loc.locked)
                      IconButton(
                        tooltip: '删除地点',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints.tightFor(width: 24, height: 24),
                        icon: Icon(Icons.delete_outline_rounded,
                            size: 14.5, color: tokens.secondaryText),
                        onPressed: () {
                          widget.onSaveWorld(
                            widget.world.copyWith(
                              locations:
                                  locs.where((x) => x.id != loc.id).toList(),
                            ),
                          );
                        },
                      ),
                  ],
                ),
                if (loc.description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    loc.description,
                    style: TextStyle(
                      fontSize: 11.4,
                      height: 1.4,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildFactionsTab(BuildContext context) {
    final tokens = context.tavernTokens;
    final facs = widget.world.factions;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '世界势力与组织 (${facs.length})',
              style: TextStyle(
                fontSize: 13.2,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editFactionDialog(),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增势力', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (facs.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: widget.panelBg,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: widget.borderCol),
            ),
            child: Text(
              '尚未识别到世界势力，可点击上方「全量扫描世界书与记忆库」或手动新增。',
              style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
            ),
          )
        else
          ...facs.map((f) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: widget.borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              f.name,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            _CoveragePill(
                              text: f.stance,
                              color: const Color(0xFFC084FC),
                            ),
                            if (f.territory.isNotEmpty)
                              Text(
                                '领地：${f.territory}',
                                style: TextStyle(
                                    fontSize: 10.8,
                                    color: tokens.secondaryText),
                              ),
                          ],
                        ),
                      ),
                      if (!f.locked)
                        IconButton(
                          tooltip: '删除势力',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                              width: 24, height: 24),
                          icon: Icon(Icons.delete_outline_rounded,
                              size: 14.5, color: tokens.secondaryText),
                          onPressed: () {
                            widget.onSaveWorld(
                              widget.world.copyWith(
                                factions:
                                    facs.where((x) => x.id != f.id).toList(),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                  if (f.desc.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      f.desc,
                      style: TextStyle(
                        fontSize: 11.4,
                        height: 1.4,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _buildLoreAndEventsTab(BuildContext context) {
    final tokens = context.tavernTokens;
    final lore = widget.world.loreEntries;
    final events = widget.world.worldEvents;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          '已识别世界书与世界级词条 (${lore.length})',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: widget.roseColor,
          ),
        ),
        const SizedBox(height: 8),
        if (lore.isEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: widget.panelBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: widget.borderCol),
            ),
            child: Text(
              '尚未扫描到世界书词条，请确认角色卡内置或会话绑定了世界书后点击「全量扫描世界书与记忆库」。',
              style: TextStyle(fontSize: 11.4, color: tokens.secondaryText),
            ),
          )
        else
          ...lore.map((le) {
            return Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: widget.borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        le.title,
                        style: TextStyle(
                          fontSize: 12.4,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      _CoveragePill(text: le.category, color: widget.roseColor),
                      _CoveragePill(
                        text: le.source,
                        color: const Color(0xFF34D399),
                      ),
                    ],
                  ),
                  if (le.summary.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      le.summary,
                      style: TextStyle(
                        fontSize: 11.3,
                        height: 1.4,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
        const SizedBox(height: 12),
        Text(
          '世界大事与剧情时间线 (${events.length})',
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Color(0xFF38BDF8),
          ),
        ),
        const SizedBox(height: 8),
        if (events.isEmpty)
          Text(
            '暂无世界事件记录（记忆库产生剧情纪要后会自动汇总于此）。',
            style: TextStyle(fontSize: 11.4, color: tokens.secondaryText),
          )
        else
          ...events.map((ev) {
            return Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: widget.borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (ev.timeLabel.isNotEmpty)
                        _CoveragePill(
                          text: ev.timeLabel,
                          color: const Color(0xFF38BDF8),
                        ),
                      Text(
                        ev.title,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ],
                  ),
                  if (ev.summary.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      ev.summary,
                      style: TextStyle(
                        fontSize: 11.2,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _buildCurrentSceneTab(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        TextField(
          controller: widget.dayCtrl,
          decoration: const InputDecoration(
              labelText: '当前时间（如 第1日 10:40）', isDense: true),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: widget.regionCtrl,
          decoration:
              const InputDecoration(labelText: '当前区域 / 地点', isDense: true),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: widget.visCtrl,
                decoration: const InputDecoration(
                    labelText: '环境状态（公开/私密/警戒）', isDense: true),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: widget.weatherCtrl,
                decoration:
                    const InputDecoration(labelText: '天气与氛围', isDense: true),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: widget.sceneCtrl,
          maxLines: 4,
          decoration:
              const InputDecoration(labelText: '当前场景实况描述', isDense: true),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: widget.roseColor),
          onPressed: () {
            final newRegion = widget.regionCtrl.text.trim();
            final locs = List<ArcadiaWorldLocation>.from(widget.world.locations);
            if (newRegion.isNotEmpty &&
                !locs.any((x) => x.name == newRegion)) {
              locs.insert(
                0,
                ArcadiaWorldLocation(
                  id: 'loc_${DateTime.now().millisecondsSinceEpoch}',
                  name: newRegion,
                  kind: '当前地点',
                  description: widget.sceneCtrl.text.trim(),
                  isCurrent: true,
                ),
              );
            }
            widget.onSaveWorld(
              widget.world.copyWith(
                dayLabel: widget.dayCtrl.text.trim(),
                region: newRegion,
                visibility: widget.visCtrl.text.trim(),
                weather: widget.weatherCtrl.text.trim(),
                sceneDesc: widget.sceneCtrl.text.trim(),
                locations: locs
                    .map((x) => x.copyWith(isCurrent: x.name == newRegion))
                    .toList(),
              ),
            );
          },
          icon: const Icon(Icons.save_outlined, size: 16),
          label: const Text('保存世界实况'),
        ),
      ],
    );
  }

  Future<void> _editLocationDialog() async {
    final added = await showDialog<ArcadiaWorldLocation>(
      context: context,
      builder: (_) => const _AddLocationDialog(),
    );
    if (added == null) return;
    widget.onSaveWorld(
      widget.world.copyWith(
        locations: <ArcadiaWorldLocation>[added, ...widget.world.locations],
      ),
    );
  }

  Future<void> _editFactionDialog() async {
    final added = await showDialog<ArcadiaWorldFaction>(
      context: context,
      builder: (_) => const _AddFactionDialog(),
    );
    if (added == null) return;
    widget.onSaveWorld(
      widget.world.copyWith(
        factions: <ArcadiaWorldFaction>[added, ...widget.world.factions],
      ),
    );
  }
}

class _CoveragePill extends StatelessWidget {
  const _CoveragePill({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.4,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _AddLocationDialog extends StatefulWidget {
  const _AddLocationDialog();

  @override
  State<_AddLocationDialog> createState() => _AddLocationDialogState();
}

class _AddLocationDialogState extends State<_AddLocationDialog> {
  final _name = TextEditingController();
  final _kind = TextEditingController(text: '世界地点');
  final _desc = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _kind.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新增世界地点', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration:
                  const InputDecoration(labelText: '地点名称', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _kind,
              decoration:
                  const InputDecoration(labelText: '地点类型', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _desc,
              maxLines: 3,
              decoration:
                  const InputDecoration(labelText: '地点介绍', isDense: true),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final n = _name.text.trim();
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaWorldLocation(
                id: 'loc_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                kind: _kind.text.trim(),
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

class _AddFactionDialog extends StatefulWidget {
  const _AddFactionDialog();

  @override
  State<_AddFactionDialog> createState() => _AddFactionDialogState();
}

class _AddFactionDialogState extends State<_AddFactionDialog> {
  final _name = TextEditingController();
  final _stance = TextEditingController(text: '中立');
  final _territory = TextEditingController();
  final _desc = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _stance.dispose();
    _territory.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新增世界势力', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration:
                  const InputDecoration(labelText: '势力/组织名称', isDense: true),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _stance,
                    decoration:
                        const InputDecoration(labelText: '立场', isDense: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _territory,
                    decoration:
                        const InputDecoration(labelText: '势力范围', isDense: true),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _desc,
              maxLines: 3,
              decoration:
                  const InputDecoration(labelText: '势力简介', isDense: true),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final n = _name.text.trim();
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaWorldFaction(
                id: 'fac_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                stance: _stance.text.trim(),
                territory: _territory.text.trim(),
                desc: _desc.text.trim(),
              ),
            );
          },
          child: const Text('添加'),
        ),
      ],
    );
  }
}
