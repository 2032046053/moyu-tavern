import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../chat/presentation/chat_controller.dart';
import '../domain/worldbook_package.dart';
import 'worldbook_controller.dart';

/// 独立「导入世界书」与个人世界书管理页面
/// 支持：本地 .json 文件导入、粘贴 SillyTavern World Info JSON、
/// 区分「静态区常驻加载」与「动态区关键词按需触发」词条、以及直接绑定到指定角色会话
class ImportWorldbookScreen extends ConsumerStatefulWidget {
  const ImportWorldbookScreen({
    super.key,
    this.initialBindCharacterId,
  });

  final String? initialBindCharacterId;

  @override
  ConsumerState<ImportWorldbookScreen> createState() =>
      _ImportWorldbookScreenState();
}

class _ImportWorldbookScreenState extends ConsumerState<ImportWorldbookScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _titleCtrl = TextEditingController();
  final _summaryCtrl = TextEditingController();
  final _rawJsonCtrl = TextEditingController();

  List<WorldbookEntryModel> _parsedEntries = [];
  WorldbookLoadMode _defaultLoadMode = WorldbookLoadMode.hybrid;
  String? _selectedBindCharacterId;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _selectedBindCharacterId = widget.initialBindCharacterId;
  }

  @override
  void dispose() {
    _tabController.dispose();
    _titleCtrl.dispose();
    _summaryCtrl.dispose();
    _rawJsonCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickJsonFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法读取所选文件内容，请改用粘贴 JSON 文本')),
        );
        return;
      }
      final raw = utf8.decode(bytes, allowMalformed: true);
      // 超大世界书文件直接走内存解析，不塞入 TextField 防止主线程卡死
      if (raw.length <= 20000) {
        _rawJsonCtrl.text = raw;
      }
      final fallbackName = file.name.replaceAll(RegExp(r'\.json$', caseSensitive: false), '');
      _parseRawJson(raw, fallbackTitle: fallbackName);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选择文件失败：$e')),
      );
    }
  }

  void _parseRawJson(String raw, {String? fallbackTitle}) {
    final parsed = WorldbookLibraryNotifier.parseSillyTavernWorldbook(raw);
    if (parsed == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('未识别到有效的 SillyTavern 世界书 entries 结构，请检查 JSON 格式'),
        ),
      );
      return;
    }
    setState(() {
      _parsedEntries = [...parsed.entries];
      if (_titleCtrl.text.trim().isEmpty) {
        _titleCtrl.text = parsed.title.isNotEmpty
            ? parsed.title
            : (fallbackTitle ?? '导入的世界书');
      }
      if (_summaryCtrl.text.trim().isEmpty && parsed.summary.isNotEmpty) {
        _summaryCtrl.text = parsed.summary;
      }
    });
    final staticCnt = _parsedEntries.where((e) => e.isConstant).length;
    final dynamicCnt = _parsedEntries.length - staticCnt;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '解析成功：共 ${_parsedEntries.length} 条（静态常驻 $staticCnt 条 / 按需触发 $dynamicCnt 条）',
        ),
      ),
    );
  }

  void _fillSampleJson() {
    const sample = '''{
  "name": "酒馆双区世界书示例",
  "description": "演示常驻静态区词条与关键词动态触发词条分离加载",
  "entries": {
    "0": {
      "uid": 0,
      "comment": "世界观基础铁律（静态区常驻）",
      "key": [],
      "constant": true,
      "order": 10,
      "content": "墨屿位于潮汐雾海深处，城内禁止在酒馆吧台前拔剑，所有交易以星辉币结算。"
    },
    "1": {
      "uid": 1,
      "comment": "地下黑市暗语（动态区按需触发）",
      "key": ["黑市", "暗门", "情报"],
      "constant": false,
      "order": 100,
      "content": "当提及黑市或情报时，吧台最右侧的铜铃轻响三声后，通往地下情报屋的暗门才会开启。"
    }
  }
}''';
    _rawJsonCtrl.text = sample;
    _parseRawJson(sample);
  }

  Future<void> _handleImport() async {
    if (_submitting) return;
    if (_parsedEntries.isEmpty && _rawJsonCtrl.text.trim().isNotEmpty) {
      _parseRawJson(_rawJsonCtrl.text.trim());
    }
    if (_parsedEntries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先选择 .json 文件或粘贴并解析世界书 JSON')),
      );
      return;
    }

    final title = _titleCtrl.text.trim().isEmpty
        ? '个人导入世界书'
        : _titleCtrl.text.trim();
    final summary = _summaryCtrl.text.trim().isEmpty
        ? '共 ${_parsedEntries.length} 条设定（静态 ${_parsedEntries.where((e) => e.isConstant).length} / 动态 ${_parsedEntries.where((e) => !e.isConstant).length}）'
        : _summaryCtrl.text.trim();

    setState(() => _submitting = true);
    try {
      final userId = ref.read(authControllerProvider).user?.id ?? 'u_guest';
      final imported = await ref
          .read(worldbookLibraryProvider.notifier)
          .importPersonalWorldbook(
            userId: userId,
            title: title,
            summary: summary,
            entries: _parsedEntries,
            defaultLoadMode: _defaultLoadMode,
            bindToCharacterId: _selectedBindCharacterId,
          );

      // 若选择了直接绑定到指定角色，同步更新该角色会话状态
      if (_selectedBindCharacterId != null &&
          _selectedBindCharacterId!.isNotEmpty) {
        final chatCtrl =
            ref.read(chatSessionProvider(_selectedBindCharacterId!).notifier);
        await chatCtrl.bindWorldbooks(
          [imported],
          defaultMode: _defaultLoadMode,
        );
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _selectedBindCharacterId != null
                ? '已导入《${imported.title}》并绑定到所选角色'
                : '已导入《${imported.title}》至个人世界书架',
          ),
        ),
      );

      if (widget.initialBindCharacterId != null) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _titleCtrl.clear();
          _summaryCtrl.clear();
          _rawJsonCtrl.clear();
          _parsedEntries = [];
        });
        _tabController.animateTo(1);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final userId = ref.watch(authControllerProvider).user?.id ?? 'u_guest';
    final ownedBooks = ref.watch(worldbookLibraryProvider).booksForUser(userId);
    final characters = ref.watch(characterListProvider);

    final staticCount = _parsedEntries.where((e) => e.isConstant).length;
    final dynamicCount = _parsedEntries.length - staticCount;
    final isDesktop = isDesktopTavernLayout(context);

    final tabBarWidget = TabBar(
      controller: _tabController,
      indicatorColor: tokens.accent,
      labelColor: tokens.primaryText,
      unselectedLabelColor: tokens.secondaryText,
      tabs: [
        const Tab(text: '导入世界书 JSON'),
        Tab(text: '我的世界书 (${ownedBooks.length})'),
      ],
    );

    final tabBody = TabBarView(
      controller: _tabController,
      children: [
          // ────────── Tab 1: 导入新世界书 ──────────
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
            children: [
              // 顶部规则说明卡
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.1),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(0.28),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_awesome_rounded,
                            size: 16, color: tokens.accent),
                        const SizedBox(width: 6),
                        Text(
                          '酒馆双区世界书加载规则',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '• 静态区（常驻加载）：放于系统提示词静态前缀区，跨轮次稳定不变，利于 Prompt Cache 命中。\n'
                      '• 动态区（按需触发）：仅在近期对话或递归词条命中关键词时临时加载，不占用无关轮次上下文。\n'
                      '• 同一角色可在聊天室右侧抽屉同时绑定多本世界书，并独立设置每本书的加载策略。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // 文件选择与示例按钮
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _pickJsonFile,
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text('选择本地 .json 文件'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: _fillSampleJson,
                    icon: const Icon(Icons.science_outlined, size: 17),
                    label: const Text('填入示例'),
                  ),
                ],
              ),

              const SizedBox(height: 12),

              // JSON 粘贴框
              TextField(
                controller: _rawJsonCtrl,
                minLines: 4,
                maxLines: 8,
                decoration: InputDecoration(
                  labelText: '或直接粘贴 SillyTavern 世界书 JSON',
                  hintText: '支持标准 World Info JSON ({ "entries": { ... } }) 或角色卡 character_book',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: '解析 JSON',
                    icon: const Icon(Icons.play_arrow_rounded),
                    onPressed: () => _parseRawJson(_rawJsonCtrl.text.trim()),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _parseRawJson(_rawJsonCtrl.text.trim()),
                  icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                  label: const Text('立即解析上方 JSON'),
                ),
              ),

              const SizedBox(height: 8),

              // 基本信息
              TextField(
                controller: _titleCtrl,
                decoration: const InputDecoration(
                  labelText: '世界书名称',
                  hintText: '例如：赛博朋克夜之城设定集',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _summaryCtrl,
                decoration: const InputDecoration(
                  labelText: '简介备注（可选）',
                  border: OutlineInputBorder(),
                ),
              ),

              const SizedBox(height: 16),

              // 默认加载策略选择
              Text(
                '绑定时的默认分区策略',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: WorldbookLoadMode.values.map((mode) {
                  final selected = _defaultLoadMode == mode;
                  return ChoiceChip(
                    label: Text(mode.label),
                    selected: selected,
                    onSelected: (_) => setState(() => _defaultLoadMode = mode),
                  );
                }).toList(),
              ),
              const SizedBox(height: 4),
              Text(
                _defaultLoadMode.description,
                style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
              ),

              const SizedBox(height: 16),

              // 可选立即绑定到某个角色
              DropdownButtonFormField<String?>(
                value: characters.any((c) => c.id == _selectedBindCharacterId)
                    ? _selectedBindCharacterId
                    : null,
                dropdownColor: tokens.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                style: TextStyle(color: tokens.primaryText, fontSize: 13.8),
                decoration: const InputDecoration(
                  labelText: '导入后立即绑定到角色（可选，之后可随时多选绑定）',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('暂不绑定，仅存入我的个人世界书'),
                  ),
                  ...characters.map(
                    (c) => DropdownMenuItem<String?>(
                      value: c.id,
                      child: Text('立即绑定给：${c.name}'),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _selectedBindCharacterId = v),
              ),

              // 已解析词条分区预览（可逐条切换静态常驻 / 动态按需）
              if (_parsedEntries.isNotEmpty) ...[
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '已解析词条 (${_parsedEntries.length})',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '静态常驻 $staticCount | 动态触发 $dynamicCount',
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...List.generate(_parsedEntries.length, (idx) {
                  final e = _parsedEntries[idx];
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    color: tokens.surfaceElevated,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  e.title,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              Tooltip(
                                message: '点击切换此词条为静态常驻或按需触发',
                                child: Material(
                                  color: e.isConstant
                                      ? const Color(0xFF3B82F6)
                                          .withOpacityCompat(0.18)
                                      : const Color(0xFF10B981)
                                          .withOpacityCompat(0.18),
                                  shape: StadiumBorder(
                                    side: BorderSide(
                                      color: (e.isConstant
                                              ? const Color(0xFF3B82F6)
                                              : const Color(0xFF10B981))
                                          .withOpacityCompat(0.32),
                                      width: 0.75,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () {
                                      setState(() {
                                        _parsedEntries[idx] = e.copyWith(
                                          isConstant: !e.isConstant,
                                        );
                                      });
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 9,
                                        vertical: 3.5,
                                      ),
                                      child: Text(
                                        e.isConstant ? '静态区常驻' : '按需触发',
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          fontWeight: FontWeight.w700,
                                          color: e.isConstant
                                              ? const Color(0xFF60A5FA)
                                              : const Color(0xFF34D399),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            e.isConstant
                                ? '放置于系统静态区（每轮稳定加载）'
                                : '触发关键词：${e.keywords}',
                            style: TextStyle(
                              fontSize: 12.6,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            e.content,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.primaryText.withOpacityCompat(0.88),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],

              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _submitting ? null : _handleImport,
                icon: const Icon(Icons.check_circle_outline_rounded),
                label: Text(_submitting ? '正在保存…' : '确认导入世界书'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ],
          ),

          // ────────── Tab 2: 我的个人世界书列表 ──────────
          ownedBooks.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '暂无已入库的世界书\n可在左侧标签导入本地 SillyTavern JSON，或前往「世界书库」免费领取。',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: tokens.secondaryText),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
                  itemCount: ownedBooks.length,
                  itemBuilder: (context, index) {
                    final book = ownedBooks[index];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      color: tokens.surfaceElevated,
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        leading: CircleAvatar(
                          backgroundColor:
                              book.accentColor.withOpacityCompat(0.2),
                          child: Icon(
                            book.isPrivate
                                ? Icons.upload_file_rounded
                                : Icons.menu_book_rounded,
                            color: book.accentColor,
                            size: 20,
                          ),
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                book.title,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.accent.withOpacityCompat(0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                book.isPrivate ? '个人导入' : '书库领取',
                                style: TextStyle(
                                  fontSize: 11.6,
                                  color: tokens.accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            '共 ${book.effectiveEntriesCount} 条 | 静态常驻 ${book.constantCount} 条 | 动态触发 ${book.selectiveCount} 条',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                        trailing: IconButton(
                          tooltip: book.isPrivate ? '删除此私有世界书' : '从书架移除',
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            color: Colors.redAccent.withOpacityCompat(0.85),
                          ),
                          onPressed: () async {
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (dCtx) => AlertDialog(
                                title: Text(
                                  book.isPrivate
                                      ? '删除世界书《${book.title}》？'
                                      : '移出世界书《${book.title}》？',
                                ),
                                content: Text(
                                  book.isPrivate
                                      ? '此世界书为你的个人导入设定集，删除后将彻底移除并自动解绑，且无法恢复。'
                                      : '将从你的账号书库移出并自动解绑，需要时可重新在世界书库免费领取。',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dCtx, false),
                                    child: const Text('取消'),
                                  ),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Colors.redAccent,
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: () => Navigator.pop(dCtx, true),
                                    child: Text(
                                      book.isPrivate ? '确认删除' : '确认移出',
                                    ),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed != true) return;
                            try {
                              final deletedPermanently = await ref
                                  .read(worldbookLibraryProvider.notifier)
                                  .removePersonalWorldbook(
                                    userId: userId,
                                    bookId: book.id,
                                  );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      deletedPermanently
                                          ? '已彻底删除《${book.title}》'
                                          : '已从书架移出《${book.title}》',
                                    ),
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('删除失败：$e')),
                                );
                              }
                            }
                          },
                        ),
                      ),
                    );
                  },
                ),
        ],
      );

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: isDesktop
          ? null
          : AppBar(
              backgroundColor: tokens.surfaceElevated,
              title: const Text('导入与管理世界书'),
              bottom: tabBarWidget,
            ),
      body: DesktopPageStageWrapper(
        maxWidth: 960,
        stageKey: const Key('desktop_import_worldbook_stage'),
        title: '导入与管理世界书',
        subtitle: '支持本地 SillyTavern World Info JSON 解析、静态常驻 / 动态关键词触发与角色绑定',
        glyph: TavernVectorGlyph.worldbook,
        child: isDesktop
            ? Column(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: tokens.glassBorder),
                      ),
                    ),
                    child: tabBarWidget,
                  ),
                  Expanded(child: tabBody),
                ],
              )
            : tabBody,
      ),
    );
  }
}
