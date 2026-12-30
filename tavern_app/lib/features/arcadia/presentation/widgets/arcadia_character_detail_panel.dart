import 'package:flutter/material.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../domain/arcadia_models.dart';

/// 阿卡狄亚人物界面（深度对齐原版 2.18/2.24）：
/// - 左侧分组人物列表：主角 / 收藏（带好感与星标）/ 重要角色 / 次要角色（窄栏自动折叠为顶部人物选择条零溢出）；
/// - 右侧 7 大人物子页签：概览 | 技能 | 效果 | 身体 | 关系 | 纹身 | 改造；
/// - 支持一键「从记忆库/世界书拉取」与每条记录独立的编辑/锁定/删除操作。
class ArcadiaCharacterDetailPanel extends StatefulWidget {
  const ArcadiaCharacterDetailPanel({
    super.key,
    required this.state,
    required this.panelBg,
    required this.borderCol,
    required this.roseColor,
    required this.goldColor,
    required this.syncingDb,
    required this.onSelectCharacter,
    required this.onUpdateCharacter,
    required this.onDeleteCharacter,
    required this.onOpenAddCharacter,
    required this.onOpenBag,
    required this.onSyncFromDatabase,
    required this.onOpenAiSync,
  });

  final ArcadiaSessionState state;
  final Color panelBg;
  final Color borderCol;
  final Color roseColor;
  final Color goldColor;
  final bool syncingDb;
  final ValueChanged<String> onSelectCharacter;
  final ValueChanged<ArcadiaRoleCharacter> onUpdateCharacter;
  final ValueChanged<ArcadiaRoleCharacter> onDeleteCharacter;
  final VoidCallback onOpenAddCharacter;
  final ValueChanged<ArcadiaRoleCharacter> onOpenBag;
  final VoidCallback onSyncFromDatabase;
  final VoidCallback onOpenAiSync;

  @override
  State<ArcadiaCharacterDetailPanel> createState() =>
      _ArcadiaCharacterDetailPanelState();
}

class _ArcadiaCharacterDetailPanelState
    extends State<ArcadiaCharacterDetailPanel> {
  static const List<(String id, String label)> _subTabs = [
    ('overview', '概览'),
    ('skills', '技能'),
    ('effects', '效果'),
    ('body', '身体'),
    ('relations', '关系'),
    ('tattoos', '纹身'),
    ('modifications', '改造'),
  ];

  String _subTab = 'overview';
  bool _sidebarCollapsed = false;

  String _roleLabel(String role) {
    switch (role) {
      case 'protagonist':
        return '主角';
      case 'favorite':
        return '收藏';
      case 'major':
        return '重要角色';
      default:
        return '次要角色';
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final chars = widget.state.characters;
    final selected = widget.state.selectedCharacter;

    return LayoutBuilder(
      builder: (context, constraints) {
        final showLeftSidebar = constraints.maxWidth >= 600 && !_sidebarCollapsed;
        return Row(
          children: [
            if (showLeftSidebar)
              SizedBox(
                width: 196,
                child: _buildGroupedSidebar(context, chars, selected),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 顶部工具条（窄栏带人物选择器 + 拉取记忆库/新增人物）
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
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (constraints.maxWidth >= 600 && _sidebarCollapsed)
                              IconButton(
                                tooltip: '展开人物列表',
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                    width: 26, height: 26),
                                icon: Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: tokens.secondaryText,
                                ),
                                onPressed: () =>
                                    setState(() => _sidebarCollapsed = false),
                              ),
                            if (!showLeftSidebar && chars.isNotEmpty)
                              SizedBox(
                                width: constraints.maxWidth < 360 ? 150 : 180,
                                child: DropdownButtonFormField<String>(
                                  key: const Key('arcadia_char_compact_picker'),
                                  initialValue: selected?.id,
                                  isDense: true,
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 6,
                                    ),
                                    border: OutlineInputBorder(),
                                  ),
                                  items: chars
                                      .map(
                                        (c) => DropdownMenuItem<String>(
                                          value: c.id,
                                          child: Text(
                                            '${c.name} (${_roleLabel(c.role)})',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 11.8),
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (v) {
                                    if (v != null) {
                                      widget.onSelectCharacter(v);
                                    }
                                  },
                                ),
                              ),
                            FilledButton.tonalIcon(
                              key: const Key('arcadia_char_sync_db_btn'),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 9),
                              ),
                              onPressed: widget.syncingDb
                                  ? null
                                  : widget.onSyncFromDatabase,
                              icon: widget.syncingDb
                                  ? SizedBox(
                                      width: 12,
                                      height: 12,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: widget.roseColor,
                                      ),
                                    )
                                  : const Icon(Icons.storage_rounded, size: 14),
                              label: Text(
                                widget.syncingDb ? '拉取中…' : '数据库拉取',
                                style: const TextStyle(fontSize: 11.2),
                              ),
                            ),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 9),
                              ),
                              onPressed: widget.onOpenAiSync,
                              icon: Icon(
                                Icons.auto_awesome_rounded,
                                size: 13.5,
                                color: widget.roseColor,
                              ),
                              label: const Text(
                                '上下文补全',
                                style: TextStyle(fontSize: 11.2),
                              ),
                            ),
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 9),
                              ),
                              onPressed: widget.onOpenAddCharacter,
                              icon: const Icon(Icons.person_add_outlined,
                                  size: 14),
                              label: const Text(
                                '新增人物',
                                style: TextStyle(fontSize: 11.2),
                              ),
                            ),
                          ],
                        ),
                        if (selected != null) ...[
                          const SizedBox(height: 8),
                          // 人物姓名与角色标牌（点击标牌或「设为主角」可直接手动修正主/配角定位，窄栏自动换行零溢出）
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 200),
                                child: Text(
                                  selected.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              PopupMenuButton<String>(
                                key: const Key('arcadia_char_role_switcher'),
                                tooltip: '点击手动切换主角/配角定位',
                                padding: EdgeInsets.zero,
                                onSelected: (newRole) {
                                  if (newRole == selected.role) return;
                                  widget.onUpdateCharacter(
                                    selected.copyWith(
                                      role: newRole,
                                      locked: newRole == 'protagonist'
                                          ? true
                                          : selected.locked,
                                    ),
                                  );
                                },
                                itemBuilder: (_) => [
                                  PopupMenuItem<String>(
                                    value: 'protagonist',
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.workspace_premium_rounded,
                                          size: 16,
                                          color: widget.goldColor,
                                        ),
                                        const SizedBox(width: 8),
                                        const Text(
                                          '设为唯一主角',
                                          style: TextStyle(fontSize: 12.5),
                                        ),
                                      ],
                                    ),
                                  ),
                                  PopupMenuItem<String>(
                                    value: 'favorite',
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.star_rounded,
                                          size: 16,
                                          color: widget.roseColor,
                                        ),
                                        const SizedBox(width: 8),
                                        const Text(
                                          '收藏角色（核心配角）',
                                          style: TextStyle(fontSize: 12.5),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const PopupMenuItem<String>(
                                    value: 'major',
                                    child: Row(
                                      children: [
                                        Icon(Icons.person_rounded, size: 16),
                                        SizedBox(width: 8),
                                        Text(
                                          '重要角色（主要配角）',
                                          style: TextStyle(fontSize: 12.5),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const PopupMenuItem<String>(
                                    value: 'minor',
                                    child: Row(
                                      children: [
                                        Icon(Icons.person_outline_rounded,
                                            size: 16),
                                        SizedBox(width: 8),
                                        Text(
                                          '次要角色（普通配角）',
                                          style: TextStyle(fontSize: 12.5),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2.5),
                                  decoration: BoxDecoration(
                                    color: selected.role == 'protagonist'
                                        ? widget.goldColor
                                            .withValues(alpha: 0.18)
                                        : widget.roseColor
                                            .withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: selected.role == 'protagonist'
                                          ? widget.goldColor
                                              .withValues(alpha: 0.55)
                                          : widget.roseColor
                                              .withValues(alpha: 0.4),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _roleLabel(selected.role),
                                        style: TextStyle(
                                          fontSize: 10.6,
                                          fontWeight: FontWeight.w700,
                                          color: selected.role == 'protagonist'
                                              ? widget.goldColor
                                              : widget.roseColor,
                                        ),
                                      ),
                                      const SizedBox(width: 2),
                                      Icon(
                                        Icons.arrow_drop_down_rounded,
                                        size: 14,
                                        color: selected.role == 'protagonist'
                                            ? widget.goldColor
                                            : widget.roseColor,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (selected.role != 'protagonist')
                                OutlinedButton.icon(
                                  key: const Key(
                                      'arcadia_char_set_protagonist_btn'),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 0,
                                    ),
                                    minimumSize: const Size(0, 24),
                                    side: BorderSide(
                                      color: widget.goldColor
                                          .withValues(alpha: 0.5),
                                    ),
                                    foregroundColor: widget.goldColor,
                                  ),
                                  onPressed: () {
                                    widget.onUpdateCharacter(
                                      selected.copyWith(
                                        role: 'protagonist',
                                        locked: true,
                                      ),
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.workspace_premium_outlined,
                                    size: 13,
                                  ),
                                  label: const Text(
                                    '设为主角',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              if (selected.role != 'protagonist')
                                Text(
                                  '好感 ${selected.affinity >= 0 ? '+${selected.affinity}' : selected.affinity}',
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w700,
                                    color: widget.roseColor,
                                  ),
                                ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 6),
                                ),
                                onPressed: () => widget.onOpenBag(selected),
                                icon: const Icon(Icons.inventory_2_outlined,
                                    size: 13.5),
                                label: Text(
                                  '背包(${selected.items.length})',
                                  style: const TextStyle(fontSize: 11.2),
                                ),
                              ),
                              IconButton(
                                key: const Key('arcadia_char_lock_btn'),
                                tooltip: selected.locked
                                    ? '已锁定（防拉取/AI覆写定位，点此解锁）'
                                    : '锁定人物定位与档案（防自动覆写）',
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                    width: 26, height: 26),
                                icon: Icon(
                                  selected.locked
                                      ? Icons.lock_rounded
                                      : Icons.lock_open_rounded,
                                  size: 15.5,
                                  color: selected.locked
                                      ? widget.goldColor
                                      : tokens.secondaryText,
                                ),
                                onPressed: () {
                                  widget.onUpdateCharacter(
                                    selected.copyWith(locked: !selected.locked),
                                  );
                                },
                              ),
                              if (selected.role != 'protagonist')
                                IconButton(
                                  tooltip: selected.role == 'favorite'
                                      ? '取消收藏'
                                      : '加入收藏',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                      width: 26, height: 26),
                                  icon: Icon(
                                    selected.role == 'favorite'
                                        ? Icons.star_rounded
                                        : Icons.star_outline_rounded,
                                    size: 17,
                                    color: selected.role == 'favorite'
                                        ? widget.roseColor
                                        : tokens.secondaryText,
                                  ),
                                  onPressed: () {
                                    widget.onUpdateCharacter(
                                      selected.copyWith(
                                        role: selected.role == 'favorite'
                                            ? 'major'
                                            : 'favorite',
                                      ),
                                    );
                                  },
                                ),
                              if (selected.role != 'protagonist' &&
                                  !selected.locked)
                                IconButton(
                                  tooltip: '移除该人物',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                      width: 26, height: 26),
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 16,
                                    color: tokens.secondaryText,
                                  ),
                                  onPressed: () =>
                                      widget.onDeleteCharacter(selected),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          // 7 大人物子页签（概览 | 技能 | 效果 | 身体 | 关系 | 纹身 | 改造）
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: _subTabs.map((t) {
                                final active = _subTab == t.$1;
                                final badgeCount = _tabCount(selected, t.$1);
                                return Padding(
                                  padding: const EdgeInsets.only(right: 14),
                                  child: InkWell(
                                    key: Key('arcadia_char_subtab_${t.$1}'),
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
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            t.$2,
                                            style: TextStyle(
                                              fontSize: 12.6,
                                              fontWeight: active
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: active
                                                  ? widget.roseColor
                                                  : tokens.secondaryText,
                                            ),
                                          ),
                                          if (badgeCount > 0) ...[
                                            const SizedBox(width: 4),
                                            Text(
                                              '$badgeCount',
                                              style: TextStyle(
                                                fontSize: 10.2,
                                                color: active
                                                    ? widget.roseColor
                                                    : tokens.secondaryText
                                                        .withValues(alpha: 0.7),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: selected == null
                        ? Center(
                            child: Text(
                              '暂无已登记人物，可点击「数据库拉取」或「新增人物」',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          )
                        : _buildSubTabBody(context, selected),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  int _tabCount(ArcadiaRoleCharacter c, String tabId) {
    switch (tabId) {
      case 'skills':
        return c.skills.length;
      case 'effects':
        return c.effects.length;
      case 'body':
        return c.body.parts.length;
      case 'relations':
        return c.relations.length;
      case 'tattoos':
        return c.tattoos.length;
      case 'modifications':
        return c.modifications.length;
      default:
        return c.overview.attributes.length;
    }
  }

  Widget _buildGroupedSidebar(
    BuildContext context,
    List<ArcadiaRoleCharacter> chars,
    ArcadiaRoleCharacter? selected,
  ) {
    final tokens = context.tavernTokens;
    final protags = chars.where((c) => c.role == 'protagonist').toList();
    final favs = chars.where((c) => c.role == 'favorite').toList();
    final majors = chars.where((c) => c.role == 'major').toList();
    final minors = chars.where((c) => c.role == 'minor').toList();

    Widget buildCharTile(ArcadiaRoleCharacter c) {
      final isSel = selected?.id == c.id;
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: Key('arcadia_char_side_${c.id}'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => widget.onSelectCharacter(c.id),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              decoration: BoxDecoration(
                color: isSel
                    ? widget.roseColor.withValues(alpha: 0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isSel
                      ? widget.roseColor.withValues(alpha: 0.55)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 13,
                    backgroundColor: isSel
                        ? widget.roseColor.withValues(alpha: 0.28)
                        : tokens.primaryText.withValues(alpha: 0.1),
                    child: Text(
                      c.name.isNotEmpty ? c.name[0] : '?',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isSel ? widget.roseColor : tokens.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        Text(
                          c.relation.isNotEmpty
                              ? c.relation
                              : (c.title.isNotEmpty
                                  ? c.title
                                  : _roleLabel(c.role)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.4,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (c.role != 'protagonist') ...[
                    Text(
                      c.affinity > 0 ? '+${c.affinity}' : '${c.affinity}',
                      style: TextStyle(
                        fontSize: 10.6,
                        fontWeight: FontWeight.w700,
                        color: c.affinity > 0
                            ? widget.roseColor
                            : tokens.secondaryText,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(
                      c.role == 'favorite'
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      size: 13.5,
                      color: c.role == 'favorite'
                          ? widget.roseColor
                          : tokens.secondaryText.withValues(alpha: 0.55),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget buildGroup(String label, List<ArcadiaRoleCharacter> list) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 5),
            child: Row(
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                const Spacer(),
                Text(
                  '${list.length}',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: tokens.secondaryText.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
          ...list.map(buildCharTile),
        ],
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: widget.panelBg,
        border: Border(right: BorderSide(color: widget.borderCol)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 6, 6),
            child: Row(
              children: [
                Text(
                  '人物列表',
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '折叠人物列表',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints.tightFor(width: 24, height: 24),
                  icon: Icon(
                    Icons.chevron_left_rounded,
                    size: 16,
                    color: tokens.secondaryText,
                  ),
                  onPressed: () => setState(() => _sidebarCollapsed = true),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              children: [
                ...protags.map(buildCharTile),
                buildGroup('收藏', favs),
                buildGroup('重要角色', majors),
                buildGroup('次要角色', minors),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubTabBody(BuildContext context, ArcadiaRoleCharacter c) {
    switch (_subTab) {
      case 'skills':
        return _buildSkillsSection(context, c);
      case 'effects':
        return _buildEffectsSection(context, c);
      case 'body':
        return _buildBodySection(context, c);
      case 'relations':
        return _buildRelationsSection(context, c);
      case 'tattoos':
        return _buildTattoosSection(context, c);
      case 'modifications':
        return _buildModificationsSection(context, c);
      default:
        return _buildOverviewSection(context, c);
    }
  }

  // ─────────────── 1. 概览 ───────────────

  Widget _buildOverviewSection(BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    final ov = c.overview;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // 基础身份资料卡
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: widget.panelBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: widget.borderCol),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '基础概览',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: widget.roseColor,
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => _editBasicOverviewDialog(c),
                    icon: const Icon(Icons.edit_outlined, size: 13.5),
                    label: const Text('编辑资料', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _InfoChip(label: '称号', value: c.title.isEmpty ? '未设定' : c.title),
                  _InfoChip(label: '关系', value: c.relation.isEmpty ? _roleLabel(c.role) : c.relation),
                  _InfoChip(label: '位置', value: c.location.isEmpty ? '未知' : c.location),
                  _InfoChip(label: '持有', value: '${c.currency}${widget.state.currencyUnit}'),
                  if (ov.age.isNotEmpty) _InfoChip(label: '年龄', value: ov.age),
                  if (ov.gender.isNotEmpty) _InfoChip(label: '性别', value: ov.gender),
                  if (ov.race.isNotEmpty) _InfoChip(label: '种族', value: ov.race),
                  if (ov.occupation.isNotEmpty) _InfoChip(label: '职业', value: ov.occupation),
                ],
              ),
              if (c.statusTags.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: c.statusTags
                      .map(
                        (tag) => Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: widget.roseColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            tag,
                            style: TextStyle(
                              fontSize: 10.6,
                              fontWeight: FontWeight.w600,
                              color: widget.roseColor,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
              if (c.personality.isNotEmpty) ...[
                const SizedBox(height: 8),
                SelectableText(
                  '性格：${c.personality}',
                  style: TextStyle(
                    fontSize: 11.8,
                    height: 1.45,
                    color: tokens.primaryText,
                  ),
                ),
              ],
              if (c.appearance.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectableText(
                  '外貌：${c.appearance}',
                  style: TextStyle(
                    fontSize: 11.8,
                    height: 1.45,
                    color: tokens.secondaryText,
                  ),
                ),
              ],
              if (c.bio.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectableText(
                  c.bio,
                  style: TextStyle(
                    fontSize: 11.8,
                    height: 1.5,
                    color: tokens.secondaryText,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 人物核心数值属性（可由任务结算自动增减）
        Row(
          children: [
            Text(
              '人物属性 (${ov.attributes.length})',
              style: TextStyle(
                fontSize: 13,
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
              onPressed: () => _editAttributeDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增属性', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (ov.attributes.isEmpty)
          _EmptyHintBox(
            text: '暂无数值属性，可点击「新增属性」或从「任务大厅」接取任务自动增长属性。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...ov.attributes.map((a) {
            final ratio = (a.value / (a.maxValue <= 0 ? 100 : a.maxValue))
                .clamp(0.0, 1.0);
            return Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: widget.borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${a.name}  ${a.value}/${a.maxValue}${a.unit}',
                          style: TextStyle(
                            fontSize: 12.4,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      _RowActionBar(
                        locked: a.locked,
                        roseColor: widget.roseColor,
                        onEdit: () => _editAttributeDialog(c, existing: a),
                        onToggleLock: () {
                          final next = ov.attributes
                              .map((x) =>
                                  x.id == a.id ? x.copyWith(locked: !x.locked) : x)
                              .toList();
                          widget.onUpdateCharacter(
                              c.copyWith(overview: ov.copyWith(attributes: next)));
                        },
                        onDelete: a.locked
                            ? null
                            : () {
                                final next = ov.attributes
                                    .where((x) => x.id != a.id)
                                    .toList();
                                widget.onUpdateCharacter(c.copyWith(
                                    overview: ov.copyWith(attributes: next)));
                              },
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 5,
                      backgroundColor:
                          tokens.primaryText.withValues(alpha: 0.1),
                      valueColor: AlwaysStoppedAnimation<Color>(widget.roseColor),
                    ),
                  ),
                  if (a.note.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      a.note,
                      style:
                          TextStyle(fontSize: 10.8, color: tokens.secondaryText),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  // ─────────────── 2. 技能（1:1 复刻截图 1 样式：分类标签 + 熟练度 + 粉色进度条 + 编辑/锁定/删除） ───────────────

  Widget _buildSkillsSection(BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '技能',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const SizedBox(width: 6),
            _CountBadge(count: c.skills.length),
            const Spacer(),
            FilledButton.tonalIcon(
              key: const Key('arcadia_add_skill_btn'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editSkillDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增技能', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (c.skills.isEmpty)
          _EmptyHintBox(
            text: '暂无技能记录，可点击「新增技能」或「数据库拉取 / 上下文补全」。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...c.skills.map((sk) {
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
                      Flexible(
                        child: Text(
                          sk.name,
                          style: TextStyle(
                            fontSize: 13.4,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: tokens.primaryText.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          sk.category,
                          style: TextStyle(
                            fontSize: 10.4,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        sk.level,
                        style: TextStyle(
                          fontSize: 11.6,
                          fontWeight: FontWeight.w700,
                          color: widget.roseColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: (sk.progress / 100.0).clamp(0.0, 1.0),
                            minHeight: 5.5,
                            backgroundColor:
                                tokens.primaryText.withValues(alpha: 0.1),
                            valueColor:
                                AlwaysStoppedAnimation<Color>(widget.roseColor),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          sk.description.isEmpty ? '暂无技能详细描述' : sk.description,
                          style: TextStyle(
                            fontSize: 11.6,
                            height: 1.45,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      _RowActionBar(
                        locked: sk.locked,
                        roseColor: widget.roseColor,
                        onEdit: () => _editSkillDialog(c, existing: sk),
                        onToggleLock: () {
                          final next = c.skills
                              .map((x) => x.id == sk.id
                                  ? x.copyWith(locked: !x.locked)
                                  : x)
                              .toList();
                          widget.onUpdateCharacter(c.copyWith(skills: next));
                        },
                        onDelete: sk.locked
                            ? null
                            : () {
                                final next = c.skills
                                    .where((x) => x.id != sk.id)
                                    .toList();
                                widget
                                    .onUpdateCharacter(c.copyWith(skills: next));
                              },
                      ),
                    ],
                  ),
                ],
              ),
            );
          }),
      ],
    );
  }

  // ─────────────── 3. 效果 ───────────────

  Widget _buildEffectsSection(BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '当前效果',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const SizedBox(width: 6),
            _CountBadge(count: c.effects.length),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editEffectDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增效果', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (c.effects.isEmpty)
          _EmptyHintBox(
            text: '当前无激活的状态效果（增益/减益/契约/诅咒/环境）。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...c.effects.map((ef) {
            final col = arcadiaEffectKindColor(ef.kind);
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: col.withValues(alpha: 0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: col.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          ef.kind,
                          style: TextStyle(
                            fontSize: 10.4,
                            fontWeight: FontWeight.w700,
                            color: col,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          ef.name,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      _RowActionBar(
                        locked: ef.locked,
                        roseColor: widget.roseColor,
                        onEdit: () => _editEffectDialog(c, existing: ef),
                        onToggleLock: () {
                          final next = c.effects
                              .map((x) => x.id == ef.id
                                  ? x.copyWith(locked: !x.locked)
                                  : x)
                              .toList();
                          widget.onUpdateCharacter(c.copyWith(effects: next));
                        },
                        onDelete: ef.locked
                            ? null
                            : () {
                                final next = c.effects
                                    .where((x) => x.id != ef.id)
                                    .toList();
                                widget.onUpdateCharacter(
                                    c.copyWith(effects: next));
                              },
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '持续：${ef.duration.isEmpty ? '持续' : ef.duration}'
                    '${ef.intensity.isNotEmpty ? '  强度：${ef.intensity}' : ''}'
                    '${ef.source.isNotEmpty ? '  来源：${ef.source}' : ''}',
                    style:
                        TextStyle(fontSize: 10.8, color: tokens.secondaryText),
                  ),
                  if (ef.description.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      ef.description,
                      style: TextStyle(
                        fontSize: 11.6,
                        height: 1.4,
                        color: tokens.primaryText,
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

  // ─────────────── 4. 身体 ───────────────

  Widget _buildBodySection(BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    final b = c.body;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: widget.panelBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: widget.borderCol),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '身体特征与着装',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: widget.roseColor,
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => _editBodySummaryDialog(c),
                    icon: const Icon(Icons.edit_outlined, size: 13.5),
                    label: const Text('编辑身体档案', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _InfoChip(label: '身高', value: b.height.isEmpty ? '未记录' : b.height),
                  _InfoChip(label: '体型', value: b.build.isEmpty ? '未记录' : b.build),
                  _InfoChip(label: '发色', value: b.hair.isEmpty ? '未记录' : b.hair),
                  _InfoChip(label: '瞳色', value: b.eyes.isEmpty ? '未记录' : b.eyes),
                  if (b.skin.isNotEmpty) _InfoChip(label: '肤色', value: b.skin),
                ],
              ),
              if (b.clothing.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '当前着装：${b.clothing}',
                  style: TextStyle(fontSize: 11.8, color: tokens.primaryText),
                ),
              ],
              if (b.condition.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  '身体状态：${b.condition}',
                  style: TextStyle(fontSize: 11.8, color: tokens.secondaryText),
                ),
              ],
              if (b.sensitivity.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  '感官反应：${b.sensitivity}',
                  style: TextStyle(fontSize: 11.8, color: tokens.secondaryText),
                ),
              ],
              if (b.summary.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  b.summary,
                  style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Text(
              '部位记录',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const SizedBox(width: 6),
            _CountBadge(count: b.parts.length),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editBodyPartDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增部位', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (b.parts.isEmpty)
          _EmptyHintBox(
            text: '暂无细分部位状态，可手动新增或通过任务/上下文同步更新。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...b.parts.map((pt) {
            return Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: widget.borderCol),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              pt.part,
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              pt.state,
                              style: TextStyle(
                                fontSize: 11.2,
                                fontWeight: FontWeight.w600,
                                color: widget.roseColor,
                              ),
                            ),
                          ],
                        ),
                        if (pt.description.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            pt.description,
                            style: TextStyle(
                              fontSize: 11.4,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  _RowActionBar(
                    locked: pt.locked,
                    roseColor: widget.roseColor,
                    onEdit: () => _editBodyPartDialog(c, existing: pt),
                    onToggleLock: () {
                      final next = b.parts
                          .map((x) =>
                              x.id == pt.id ? x.copyWith(locked: !x.locked) : x)
                          .toList();
                      widget.onUpdateCharacter(
                          c.copyWith(body: b.copyWith(parts: next)));
                    },
                    onDelete: pt.locked
                        ? null
                        : () {
                            final next =
                                b.parts.where((x) => x.id != pt.id).toList();
                            widget.onUpdateCharacter(
                                c.copyWith(body: b.copyWith(parts: next)));
                          },
                  ),
                ],
              ),
            );
          }),
      ],
    );
  }

  // ─────────────── 5. 关系 ───────────────

  Widget _buildRelationsSection(BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '人际关系网',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const SizedBox(width: 6),
            _CountBadge(count: c.relations.length),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editRelationDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增关系', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (c.relations.isEmpty)
          _EmptyHintBox(
            text: '暂无关系记录，可点击「数据库拉取」自动同步登场人物关系。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...c.relations.map((r) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(11),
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
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              r.targetName,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: widget.roseColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                r.relationType,
                                style: TextStyle(
                                  fontSize: 10.6,
                                  fontWeight: FontWeight.w600,
                                  color: widget.roseColor,
                                ),
                              ),
                            ),
                            Text(
                              '好感 ${r.affinity >= 0 ? '+${r.affinity}' : r.affinity}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: widget.goldColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _RowActionBar(
                        locked: r.locked,
                        roseColor: widget.roseColor,
                        onEdit: () => _editRelationDialog(c, existing: r),
                        onToggleLock: () {
                          final next = c.relations
                              .map((x) => x.id == r.id
                                  ? x.copyWith(locked: !x.locked)
                                  : x)
                              .toList();
                          widget.onUpdateCharacter(c.copyWith(relations: next));
                        },
                        onDelete: r.locked
                            ? null
                            : () {
                                final next = c.relations
                                    .where((x) => x.id != r.id)
                                    .toList();
                                widget.onUpdateCharacter(
                                    c.copyWith(relations: next));
                              },
                      ),
                    ],
                  ),
                  if (r.attitude.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '态度：${r.attitude}',
                      style: TextStyle(
                          fontSize: 11.2, color: tokens.secondaryText),
                    ),
                  ],
                  if (r.summary.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      r.summary,
                      style: TextStyle(
                        fontSize: 11.6,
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

  // ─────────────── 6. 纹身 ───────────────

  Widget _buildTattoosSection(BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '纹身与印记',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const SizedBox(width: 6),
            _CountBadge(count: c.tattoos.length),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editTattooDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增纹身', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (c.tattoos.isEmpty)
          _EmptyHintBox(
            text: '暂无纹身或印记记录，可手动新增或通过任务完成自动铭刻。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...c.tattoos.map((t) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: const Color(0xFFC084FC).withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              t.name,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            _SmallBadge(
                              text: t.kind,
                              color: const Color(0xFFC084FC),
                            ),
                            _SmallBadge(
                              text: t.part,
                              color: widget.roseColor,
                            ),
                          ],
                        ),
                      ),
                      _RowActionBar(
                        locked: t.locked,
                        roseColor: widget.roseColor,
                        onEdit: () => _editTattooDialog(c, existing: t),
                        onToggleLock: () {
                          final next = c.tattoos
                              .map((x) => x.id == t.id
                                  ? x.copyWith(locked: !x.locked)
                                  : x)
                              .toList();
                          widget.onUpdateCharacter(c.copyWith(tattoos: next));
                        },
                        onDelete: t.locked
                            ? null
                            : () {
                                final next = c.tattoos
                                    .where((x) => x.id != t.id)
                                    .toList();
                                widget.onUpdateCharacter(
                                    c.copyWith(tattoos: next));
                              },
                      ),
                    ],
                  ),
                  if (t.effect.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      '效果：${t.effect}',
                      style: const TextStyle(
                        fontSize: 11.4,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFC084FC),
                      ),
                    ),
                  ],
                  if (t.description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      t.description,
                      style: TextStyle(
                        fontSize: 11.6,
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

  // ─────────────── 7. 改造 ───────────────

  Widget _buildModificationsSection(
      BuildContext context, ArcadiaRoleCharacter c) {
    final tokens = context.tavernTokens;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Text(
              '身体与深度改造',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: widget.roseColor,
              ),
            ),
            const SizedBox(width: 6),
            _CountBadge(count: c.modifications.length),
            const Spacer(),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
              onPressed: () => _editModDialog(c),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('新增改造', style: TextStyle(fontSize: 11.2)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (c.modifications.isEmpty)
          _EmptyHintBox(
            text: '暂无身体/机械/生物/魔法/精神改造记录。',
            panelBg: widget.panelBg,
            borderCol: widget.borderCol,
          )
        else
          ...c.modifications.map((m) {
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: widget.panelBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              m.name,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            _SmallBadge(
                              text: m.kind,
                              color: const Color(0xFF38BDF8),
                            ),
                            _SmallBadge(
                              text: m.part,
                              color: widget.roseColor,
                            ),
                            if (m.state.isNotEmpty)
                              Text(
                                m.state,
                                style: const TextStyle(
                                  fontSize: 10.6,
                                  color: Color(0xFF34D399),
                                ),
                              ),
                          ],
                        ),
                      ),
                      _RowActionBar(
                        locked: m.locked,
                        roseColor: widget.roseColor,
                        onEdit: () => _editModDialog(c, existing: m),
                        onToggleLock: () {
                          final next = c.modifications
                              .map((x) => x.id == m.id
                                  ? x.copyWith(locked: !x.locked)
                                  : x)
                              .toList();
                          widget.onUpdateCharacter(
                              c.copyWith(modifications: next));
                        },
                        onDelete: m.locked
                            ? null
                            : () {
                                final next = c.modifications
                                    .where((x) => x.id != m.id)
                                    .toList();
                                widget.onUpdateCharacter(
                                    c.copyWith(modifications: next));
                              },
                      ),
                    ],
                  ),
                  if (m.effect.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      '功能效果：${m.effect}',
                      style: const TextStyle(
                        fontSize: 11.4,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF38BDF8),
                      ),
                    ),
                  ],
                  if (m.description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      m.description,
                      style: TextStyle(
                        fontSize: 11.6,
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

  // ─────────────── 各子模块编辑弹窗（安全 StatefulWidget 独立管理控制器生命周期） ───────────────

  Future<void> _editBasicOverviewDialog(ArcadiaRoleCharacter c) async {
    final res = await showDialog<ArcadiaRoleCharacter>(
      context: context,
      builder: (_) => _EditCharOverviewDialog(character: c),
    );
    if (res != null) widget.onUpdateCharacter(res);
  }

  Future<void> _editAttributeDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaCharacterAttribute? existing,
  }) async {
    final res = await showDialog<ArcadiaCharacterAttribute>(
      context: context,
      builder: (_) => _EditAttributeDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaCharacterAttribute>.from(c.overview.attributes);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(
      c.copyWith(overview: c.overview.copyWith(attributes: list)),
    );
  }

  Future<void> _editSkillDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaSkillRecord? existing,
  }) async {
    final res = await showDialog<ArcadiaSkillRecord>(
      context: context,
      builder: (_) => _EditSkillDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaSkillRecord>.from(c.skills);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(c.copyWith(skills: list));
  }

  Future<void> _editEffectDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaEffectRecord? existing,
  }) async {
    final res = await showDialog<ArcadiaEffectRecord>(
      context: context,
      builder: (_) => _EditEffectDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaEffectRecord>.from(c.effects);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(c.copyWith(effects: list));
  }

  Future<void> _editBodySummaryDialog(ArcadiaRoleCharacter c) async {
    final res = await showDialog<ArcadiaBodyState>(
      context: context,
      builder: (_) => _EditBodySummaryDialog(body: c.body),
    );
    if (res != null) {
      widget.onUpdateCharacter(c.copyWith(body: res));
    }
  }

  Future<void> _editBodyPartDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaBodyPart? existing,
  }) async {
    final res = await showDialog<ArcadiaBodyPart>(
      context: context,
      builder: (_) => _EditBodyPartDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaBodyPart>.from(c.body.parts);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(c.copyWith(body: c.body.copyWith(parts: list)));
  }

  Future<void> _editRelationDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaRelationRecord? existing,
  }) async {
    final res = await showDialog<ArcadiaRelationRecord>(
      context: context,
      builder: (_) => _EditRelationDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaRelationRecord>.from(c.relations);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(c.copyWith(relations: list));
  }

  Future<void> _editTattooDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaTattooRecord? existing,
  }) async {
    final res = await showDialog<ArcadiaTattooRecord>(
      context: context,
      builder: (_) => _EditTattooDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaTattooRecord>.from(c.tattoos);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(c.copyWith(tattoos: list));
  }

  Future<void> _editModDialog(
    ArcadiaRoleCharacter c, {
    ArcadiaModificationRecord? existing,
  }) async {
    final res = await showDialog<ArcadiaModificationRecord>(
      context: context,
      builder: (_) => _EditModDialog(existing: existing),
    );
    if (res == null) return;
    final list = List<ArcadiaModificationRecord>.from(c.modifications);
    final idx = list.indexWhere((x) => x.id == res.id);
    if (idx >= 0) {
      list[idx] = res;
    } else {
      list.add(res);
    }
    widget.onUpdateCharacter(c.copyWith(modifications: list));
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.primaryText.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$label：$value',
        style: TextStyle(fontSize: 11.2, color: tokens.primaryText),
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: tokens.primaryText.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: 10.6,
          fontWeight: FontWeight.w700,
          color: tokens.secondaryText,
        ),
      ),
    );
  }
}

class _SmallBadge extends StatelessWidget {
  const _SmallBadge({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.2,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _EmptyHintBox extends StatelessWidget {
  const _EmptyHintBox({
    required this.text,
    required this.panelBg,
    required this.borderCol,
  });
  final String text;
  final Color panelBg;
  final Color borderCol;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: panelBg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: borderCol),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
      ),
    );
  }
}

class _RowActionBar extends StatelessWidget {
  const _RowActionBar({
    required this.locked,
    required this.roseColor,
    required this.onEdit,
    required this.onToggleLock,
    required this.onDelete,
  });

  final bool locked;
  final Color roseColor;
  final VoidCallback onEdit;
  final VoidCallback onToggleLock;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ActionIcon(
          tooltip: '编辑',
          icon: Icons.edit_outlined,
          color: tokens.secondaryText,
          onTap: onEdit,
        ),
        _ActionIcon(
          tooltip: locked ? '已锁定（防自动覆盖）' : '锁定条目',
          icon: locked ? Icons.lock_rounded : Icons.lock_open_rounded,
          color: locked ? roseColor : tokens.secondaryText,
          onTap: onToggleLock,
        ),
        _ActionIcon(
          tooltip: locked ? '请先解锁再删除' : '删除',
          icon: Icons.delete_outline_rounded,
          color: onDelete == null
              ? tokens.secondaryText.withValues(alpha: 0.3)
              : tokens.secondaryText,
          onTap: onDelete,
        ),
      ],
    );
  }
}

class _ActionIcon extends StatelessWidget {
  const _ActionIcon({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 14.5, color: color),
        ),
      ),
    );
  }
}

// ─────────────── 独立弹窗组件群 ───────────────

class _EditCharOverviewDialog extends StatefulWidget {
  const _EditCharOverviewDialog({required this.character});
  final ArcadiaRoleCharacter character;

  @override
  State<_EditCharOverviewDialog> createState() =>
      _EditCharOverviewDialogState();
}

class _EditCharOverviewDialogState extends State<_EditCharOverviewDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.character.name);
  late final TextEditingController _title =
      TextEditingController(text: widget.character.title);
  late final TextEditingController _relation =
      TextEditingController(text: widget.character.relation);
  late final TextEditingController _location =
      TextEditingController(text: widget.character.location);
  late final TextEditingController _affinity =
      TextEditingController(text: '${widget.character.affinity}');
  late final TextEditingController _age =
      TextEditingController(text: widget.character.overview.age);
  late final TextEditingController _gender =
      TextEditingController(text: widget.character.overview.gender);
  late final TextEditingController _race =
      TextEditingController(text: widget.character.overview.race);
  late final TextEditingController _occupation =
      TextEditingController(text: widget.character.overview.occupation);
  late final TextEditingController _personality =
      TextEditingController(text: widget.character.personality);
  late final TextEditingController _appearance =
      TextEditingController(text: widget.character.appearance);
  late final TextEditingController _bio =
      TextEditingController(text: widget.character.bio);
  late String _role = widget.character.role;
  late bool _locked = widget.character.locked;

  @override
  void dispose() {
    _name.dispose();
    _title.dispose();
    _relation.dispose();
    _location.dispose();
    _affinity.dispose();
    _age.dispose();
    _gender.dispose();
    _race.dispose();
    _occupation.dispose();
    _personality.dispose();
    _appearance.dispose();
    _bio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑人物基础概览', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('arcadia_edit_overview_role_dropdown'),
                initialValue: const [
                  'protagonist',
                  'favorite',
                  'major',
                  'minor',
                ].contains(_role)
                    ? _role
                    : 'major',
                isExpanded: true,
                isDense: true,
                decoration: const InputDecoration(
                  labelText: '角色定位（主角/配角）',
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'protagonist',
                    child: Text(
                      '主角（设为唯一主角）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: 'favorite',
                    child: Text(
                      '收藏角色（核心配角）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: 'major',
                    child: Text(
                      '重要角色（主要配角）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: 'minor',
                    child: Text(
                      '次要角色（普通配角）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() {
                    _role = v;
                    if (v == 'protagonist') {
                      _locked = true;
                    }
                  });
                },
              ),
              const SizedBox(height: 6),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  '锁定角色定位与资料（防止拉取/AI自动覆写）',
                  style: TextStyle(fontSize: 12),
                ),
                value: _locked,
                onChanged: (v) => setState(() => _locked = v),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _name,
                      decoration:
                          const InputDecoration(labelText: '姓名', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _title,
                      decoration:
                          const InputDecoration(labelText: '称号', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _relation,
                      decoration:
                          const InputDecoration(labelText: '关系', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _affinity,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                          labelText: '好感度', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _age,
                      decoration:
                          const InputDecoration(labelText: '年龄', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _gender,
                      decoration:
                          const InputDecoration(labelText: '性别', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _race,
                      decoration:
                          const InputDecoration(labelText: '种族', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _occupation,
                      decoration: const InputDecoration(
                          labelText: '职业/身份', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _location,
                      decoration: const InputDecoration(
                          labelText: '当前位置', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _personality,
                minLines: 1,
                maxLines: 4,
                decoration:
                    const InputDecoration(labelText: '性格特征', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _appearance,
                minLines: 1,
                maxLines: 4,
                decoration:
                    const InputDecoration(labelText: '外貌概要', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _bio,
                minLines: 4,
                maxLines: 10,
                decoration:
                    const InputDecoration(labelText: '完整人物档案 / 简介', isDense: true),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final n = _name.text.trim();
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              widget.character.copyWith(
                name: n,
                role: _role,
                locked: _locked,
                title: _title.text.trim(),
                relation: _relation.text.trim(),
                location: _location.text.trim(),
                affinity: int.tryParse(_affinity.text.trim()) ??
                    widget.character.affinity,
                personality: _personality.text.trim(),
                appearance: _appearance.text.trim(),
                bio: _bio.text.trim(),
                overview: widget.character.overview.copyWith(
                  age: _age.text.trim(),
                  gender: _gender.text.trim(),
                  race: _race.text.trim(),
                  occupation: _occupation.text.trim(),
                ),
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditAttributeDialog extends StatefulWidget {
  const _EditAttributeDialog({this.existing});
  final ArcadiaCharacterAttribute? existing;

  @override
  State<_EditAttributeDialog> createState() => _EditAttributeDialogState();
}

class _EditAttributeDialogState extends State<_EditAttributeDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _val =
      TextEditingController(text: '${widget.existing?.value ?? 50}');
  late final TextEditingController _max =
      TextEditingController(text: '${widget.existing?.maxValue ?? 100}');
  late final TextEditingController _note =
      TextEditingController(text: widget.existing?.note ?? '');

  @override
  void dispose() {
    _name.dispose();
    _val.dispose();
    _max.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '新增人物属性' : '编辑人物属性',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(
                  labelText: '属性名（如 魅力 / 顺从度 / 理智）', isDense: true),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _val,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: '当前值', isDense: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _max,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: '上限值', isDense: true),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              decoration:
                  const InputDecoration(labelText: '备注说明（可选）', isDense: true),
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
              ArcadiaCharacterAttribute(
                id: widget.existing?.id ??
                    'attr_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                value: int.tryParse(_val.text.trim()) ?? 0,
                maxValue: (int.tryParse(_max.text.trim()) ?? 100).clamp(1, 999999),
                note: _note.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('确定'),
        ),
      ],
    );
  }
}

class _EditSkillDialog extends StatefulWidget {
  const _EditSkillDialog({this.existing});
  final ArcadiaSkillRecord? existing;

  @override
  State<_EditSkillDialog> createState() => _EditSkillDialogState();
}

class _EditSkillDialogState extends State<_EditSkillDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _desc =
      TextEditingController(text: widget.existing?.description ?? '');
  late String _category = widget.existing?.category ?? '体术';
  late String _level = widget.existing?.level ?? '熟练';
  late double _progress = (widget.existing?.progress ?? 55).toDouble();

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cats = kArcadiaSkillCategories.contains(_category)
        ? kArcadiaSkillCategories
        : <String>[...kArcadiaSkillCategories, _category];
    final lvls = kArcadiaSkillLevels.contains(_level)
        ? kArcadiaSkillLevels
        : <String>[...kArcadiaSkillLevels, _level];
    return AlertDialog(
      title: Text(widget.existing == null ? '新增技能' : '编辑技能',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                decoration:
                    const InputDecoration(labelText: '技能名称', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _category,
                      isDense: true,
                      decoration:
                          const InputDecoration(labelText: '分类', isDense: true),
                      items: cats
                          .map((e) =>
                              DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _category = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _level,
                      isDense: true,
                      decoration:
                          const InputDecoration(labelText: '熟练度', isDense: true),
                      items: lvls
                          .map((e) =>
                              DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _level = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('进度 ${_progress.round()}%',
                      style: const TextStyle(fontSize: 11.8)),
                  Expanded(
                    child: Slider(
                      value: _progress.clamp(0, 100),
                      min: 0,
                      max: 100,
                      divisions: 20,
                      onChanged: (v) => setState(() => _progress = v),
                    ),
                  ),
                ],
              ),
              TextField(
                controller: _desc,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '技能描述', isDense: true),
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
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaSkillRecord(
                id: widget.existing?.id ??
                    'sk_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                category: _category,
                level: _level,
                progress: _progress.round(),
                description: _desc.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditEffectDialog extends StatefulWidget {
  const _EditEffectDialog({this.existing});
  final ArcadiaEffectRecord? existing;

  @override
  State<_EditEffectDialog> createState() => _EditEffectDialogState();
}

class _EditEffectDialogState extends State<_EditEffectDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _duration =
      TextEditingController(text: widget.existing?.duration ?? '持续');
  late final TextEditingController _source =
      TextEditingController(text: widget.existing?.source ?? '');
  late final TextEditingController _desc =
      TextEditingController(text: widget.existing?.description ?? '');
  late String _kind = widget.existing?.kind ?? '状态';

  @override
  void dispose() {
    _name.dispose();
    _duration.dispose();
    _source.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kinds = kArcadiaEffectKinds.contains(_kind)
        ? kArcadiaEffectKinds
        : <String>[...kArcadiaEffectKinds, _kind];
    return AlertDialog(
      title: Text(widget.existing == null ? '新增效果' : '编辑效果',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                decoration:
                    const InputDecoration(labelText: '效果名称', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _kind,
                      isDense: true,
                      decoration:
                          const InputDecoration(labelText: '类型', isDense: true),
                      items: kinds
                          .map((e) =>
                              DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _kind = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _duration,
                      decoration: const InputDecoration(
                          labelText: '持续时间', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _source,
                decoration:
                    const InputDecoration(labelText: '效果来源', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _desc,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '效果描述', isDense: true),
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
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaEffectRecord(
                id: widget.existing?.id ??
                    'ef_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                kind: _kind,
                duration: _duration.text.trim(),
                source: _source.text.trim(),
                description: _desc.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditBodySummaryDialog extends StatefulWidget {
  const _EditBodySummaryDialog({required this.body});
  final ArcadiaBodyState body;

  @override
  State<_EditBodySummaryDialog> createState() => _EditBodySummaryDialogState();
}

class _EditBodySummaryDialogState extends State<_EditBodySummaryDialog> {
  late final TextEditingController _height =
      TextEditingController(text: widget.body.height);
  late final TextEditingController _build =
      TextEditingController(text: widget.body.build);
  late final TextEditingController _hair =
      TextEditingController(text: widget.body.hair);
  late final TextEditingController _eyes =
      TextEditingController(text: widget.body.eyes);
  late final TextEditingController _skin =
      TextEditingController(text: widget.body.skin);
  late final TextEditingController _clothing =
      TextEditingController(text: widget.body.clothing);
  late final TextEditingController _condition =
      TextEditingController(text: widget.body.condition);
  late final TextEditingController _sensitivity =
      TextEditingController(text: widget.body.sensitivity);
  late final TextEditingController _summary =
      TextEditingController(text: widget.body.summary);

  @override
  void dispose() {
    _height.dispose();
    _build.dispose();
    _hair.dispose();
    _eyes.dispose();
    _skin.dispose();
    _clothing.dispose();
    _condition.dispose();
    _sensitivity.dispose();
    _summary.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑身体档案', style: TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _height,
                      decoration:
                          const InputDecoration(labelText: '身高', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _build,
                      decoration: const InputDecoration(
                          labelText: '体型/三围', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _hair,
                      decoration:
                          const InputDecoration(labelText: '发色', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _eyes,
                      decoration:
                          const InputDecoration(labelText: '瞳色', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _skin,
                      decoration:
                          const InputDecoration(labelText: '肤色', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _clothing,
                decoration:
                    const InputDecoration(labelText: '当前着装', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _condition,
                decoration:
                    const InputDecoration(labelText: '身体状态', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _sensitivity,
                decoration:
                    const InputDecoration(labelText: '感官反应', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _summary,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '补充描述', isDense: true),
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
          onPressed: () => Navigator.of(context).pop(
            widget.body.copyWith(
              height: _height.text.trim(),
              build: _build.text.trim(),
              hair: _hair.text.trim(),
              eyes: _eyes.text.trim(),
              skin: _skin.text.trim(),
              clothing: _clothing.text.trim(),
              condition: _condition.text.trim(),
              sensitivity: _sensitivity.text.trim(),
              summary: _summary.text.trim(),
            ),
          ),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditBodyPartDialog extends StatefulWidget {
  const _EditBodyPartDialog({this.existing});
  final ArcadiaBodyPart? existing;

  @override
  State<_EditBodyPartDialog> createState() => _EditBodyPartDialogState();
}

class _EditBodyPartDialogState extends State<_EditBodyPartDialog> {
  late final TextEditingController _part =
      TextEditingController(text: widget.existing?.part ?? '');
  late final TextEditingController _state =
      TextEditingController(text: widget.existing?.state ?? '正常');
  late final TextEditingController _desc =
      TextEditingController(text: widget.existing?.description ?? '');

  @override
  void dispose() {
    _part.dispose();
    _state.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '新增身体部位记录' : '编辑身体部位',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _part,
              decoration:
                  const InputDecoration(labelText: '部位名称', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _state,
              decoration:
                  const InputDecoration(labelText: '当前状态', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _desc,
              maxLines: 3,
              decoration:
                  const InputDecoration(labelText: '详细描述', isDense: true),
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
            final p = _part.text.trim();
            if (p.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaBodyPart(
                id: widget.existing?.id ??
                    'bp_${DateTime.now().millisecondsSinceEpoch}',
                part: p,
                state: _state.text.trim(),
                description: _desc.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditRelationDialog extends StatefulWidget {
  const _EditRelationDialog({this.existing});
  final ArcadiaRelationRecord? existing;

  @override
  State<_EditRelationDialog> createState() => _EditRelationDialogState();
}

class _EditRelationDialogState extends State<_EditRelationDialog> {
  late final TextEditingController _target =
      TextEditingController(text: widget.existing?.targetName ?? '');
  late final TextEditingController _type =
      TextEditingController(text: widget.existing?.relationType ?? '相识');
  late final TextEditingController _aff =
      TextEditingController(text: '${widget.existing?.affinity ?? 0}');
  late final TextEditingController _att =
      TextEditingController(text: widget.existing?.attitude ?? '');
  late final TextEditingController _sum =
      TextEditingController(text: widget.existing?.summary ?? '');

  @override
  void dispose() {
    _target.dispose();
    _type.dispose();
    _aff.dispose();
    _att.dispose();
    _sum.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '新增人际关系' : '编辑人际关系',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _target,
                decoration:
                    const InputDecoration(labelText: '对象名称', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _type,
                      decoration: const InputDecoration(
                          labelText: '关系类型', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _aff,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: '好感度', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _att,
                decoration:
                    const InputDecoration(labelText: '态度/印象', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _sum,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '关系摘要', isDense: true),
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
            final t = _target.text.trim();
            if (t.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaRelationRecord(
                id: widget.existing?.id ??
                    'rel_${DateTime.now().millisecondsSinceEpoch}',
                targetName: t,
                relationType: _type.text.trim(),
                affinity: int.tryParse(_aff.text.trim()) ?? 0,
                attitude: _att.text.trim(),
                summary: _sum.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditTattooDialog extends StatefulWidget {
  const _EditTattooDialog({this.existing});
  final ArcadiaTattooRecord? existing;

  @override
  State<_EditTattooDialog> createState() => _EditTattooDialogState();
}

class _EditTattooDialogState extends State<_EditTattooDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _part =
      TextEditingController(text: widget.existing?.part ?? '锁骨');
  late final TextEditingController _effect =
      TextEditingController(text: widget.existing?.effect ?? '');
  late final TextEditingController _desc =
      TextEditingController(text: widget.existing?.description ?? '');
  late String _kind = widget.existing?.kind ?? '普通纹身';

  @override
  void dispose() {
    _name.dispose();
    _part.dispose();
    _effect.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kinds = kArcadiaTattooKinds.contains(_kind)
        ? kArcadiaTattooKinds
        : <String>[...kArcadiaTattooKinds, _kind];
    return AlertDialog(
      title: Text(widget.existing == null ? '新增纹身/印记' : '编辑纹身/印记',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                decoration:
                    const InputDecoration(labelText: '纹身/印记名称', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _kind,
                      isDense: true,
                      decoration:
                          const InputDecoration(labelText: '类型', isDense: true),
                      items: kinds
                          .map((e) =>
                              DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _kind = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _part,
                      decoration:
                          const InputDecoration(labelText: '部位', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _effect,
                decoration:
                    const InputDecoration(labelText: '附带效果', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _desc,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '图案与说明', isDense: true),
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
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaTattooRecord(
                id: widget.existing?.id ??
                    'tat_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                part: _part.text.trim(),
                kind: _kind,
                effect: _effect.text.trim(),
                description: _desc.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _EditModDialog extends StatefulWidget {
  const _EditModDialog({this.existing});
  final ArcadiaModificationRecord? existing;

  @override
  State<_EditModDialog> createState() => _EditModDialogState();
}

class _EditModDialogState extends State<_EditModDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _part =
      TextEditingController(text: widget.existing?.part ?? '全身');
  late final TextEditingController _state =
      TextEditingController(text: widget.existing?.state ?? '运行正常');
  late final TextEditingController _effect =
      TextEditingController(text: widget.existing?.effect ?? '');
  late final TextEditingController _desc =
      TextEditingController(text: widget.existing?.description ?? '');
  late String _kind = widget.existing?.kind ?? '身体改造';

  @override
  void dispose() {
    _name.dispose();
    _part.dispose();
    _state.dispose();
    _effect.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kinds = kArcadiaModKinds.contains(_kind)
        ? kArcadiaModKinds
        : <String>[...kArcadiaModKinds, _kind];
    return AlertDialog(
      title: Text(widget.existing == null ? '新增改造记录' : '编辑改造记录',
          style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                decoration:
                    const InputDecoration(labelText: '改造名称', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _kind,
                      isDense: true,
                      decoration:
                          const InputDecoration(labelText: '类型', isDense: true),
                      items: kinds
                          .map((e) =>
                              DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _kind = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _part,
                      decoration:
                          const InputDecoration(labelText: '部位', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _state,
                decoration:
                    const InputDecoration(labelText: '运行状态', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _effect,
                decoration:
                    const InputDecoration(labelText: '功能效果', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _desc,
                maxLines: 3,
                decoration:
                    const InputDecoration(labelText: '详细说明', isDense: true),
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
            if (n.isEmpty) return;
            Navigator.of(context).pop(
              ArcadiaModificationRecord(
                id: widget.existing?.id ??
                    'mod_${DateTime.now().millisecondsSinceEpoch}',
                name: n,
                part: _part.text.trim(),
                kind: _kind,
                state: _state.text.trim(),
                effect: _effect.text.trim(),
                description: _desc.text.trim(),
                locked: widget.existing?.locked ?? false,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
