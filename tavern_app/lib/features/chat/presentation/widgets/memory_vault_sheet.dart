import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 墨屿酒馆 · 原生结构化记忆工坊、上下文压缩（导演插件协同）与 AI 语义世界书四合一工作台
Future<bool> showMemoryVaultSheet(
  BuildContext context, {
  required String chatId,
  required String characterName,
  required Color accentColor,
  int initialTab = 0,
}) async {
  final isWide = MediaQuery.sizeOf(context).width >= 820;
  if (isWide) {
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920, maxHeight: 740),
          child: _MemoryVaultStudio(
            chatId: chatId,
            characterName: characterName,
            accentColor: accentColor,
            initialTab: initialTab,
            asDialog: true,
          ),
        ),
      ),
    );
    return res == true;
  }
  final res = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => FractionallySizedBox(
      heightFactor: 0.90,
      child: _MemoryVaultStudio(
        chatId: chatId,
        characterName: characterName,
        accentColor: accentColor,
        initialTab: initialTab,
        asDialog: false,
      ),
    ),
  );
  return res == true;
}

class _MemoryVaultStudio extends StatefulWidget {
  const _MemoryVaultStudio({
    required this.chatId,
    required this.characterName,
    required this.accentColor,
    required this.initialTab,
    required this.asDialog,
  });

  final String chatId;
  final String characterName;
  final Color accentColor;
  final int initialTab;
  final bool asDialog;

  @override
  State<_MemoryVaultStudio> createState() => _MemoryVaultStudioState();
}

class _MemoryVaultStudioState extends State<_MemoryVaultStudio>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final _api = TavernApiClient.instance;

  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _error;

  Map<String, dynamic> _vaultConfig = <String, dynamic>{};
  Map<String, dynamic> _vaultStats = <String, dynamic>{};
  List<Map<String, dynamic>> _entries = <Map<String, dynamic>>[];
  String _defaultRecallMode = 'hybrid';

  // Tab 2: 0=纪要, 1=多维表
  int _dataSubTab = 0;
  int _selectedTableIdx = 0;

  // Tab 3: AI 语义世界书
  Map<String, dynamic> _agentConfig = <String, dynamic>{};
  List<Map<String, dynamic>> _agentBooks = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _agentEntries = <Map<String, dynamic>>[];
  final Set<String> _selectedSkillKeys = <String>{};
  String _agentSearch = '';

  // Tab 4: 辅助模型与向量/重排
  Map<String, dynamic> _auxConfig = <String, dynamic>{};
  List<Map<String, dynamic>> _savedModels = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _officialModels = <Map<String, dynamic>>[];
  final _extractUrlCtrl = TextEditingController();
  final _extractKeyCtrl = TextEditingController();
  final _extractModelCtrl = TextEditingController();
  final _recallUrlCtrl = TextEditingController();
  final _recallKeyCtrl = TextEditingController();
  final _recallModelCtrl = TextEditingController();
  final _embUrlCtrl = TextEditingController();
  final _embKeyCtrl = TextEditingController();
  final _embModelCtrl = TextEditingController();
  final _rerankUrlCtrl = TextEditingController();
  final _rerankKeyCtrl = TextEditingController();
  final _rerankModelCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(
      length: 4,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 3),
    );
    _loadAll();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _extractUrlCtrl.dispose();
    _extractKeyCtrl.dispose();
    _extractModelCtrl.dispose();
    _recallUrlCtrl.dispose();
    _recallKeyCtrl.dispose();
    _recallModelCtrl.dispose();
    _embUrlCtrl.dispose();
    _embKeyCtrl.dispose();
    _embModelCtrl.dispose();
    _rerankUrlCtrl.dispose();
    _rerankKeyCtrl.dispose();
    _rerankModelCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _api.getJson('/api/chats/${widget.chatId}/memory-vault'),
        _api.getJson('/api/chats/${widget.chatId}/agent-worldbook'),
        _api.getJson('/api/memory/aux-config'),
      ]);
      if (!mounted) return;
      final vault = results[0];
      final agent = results[1];
      final aux = results[2];

      final auxCfg = Map<String, dynamic>.from(
        (aux['config'] as Map?) ?? const <String, dynamic>{},
      );
      _syncAuxControllers(auxCfg);

      setState(() {
        _vaultConfig = Map<String, dynamic>.from(
          (vault['config'] as Map?) ?? const <String, dynamic>{},
        );
        _vaultStats = Map<String, dynamic>.from(
          (vault['stats'] as Map?) ?? const <String, dynamic>{},
        );
        _entries = ((vault['entries'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _defaultRecallMode =
            (vault['defaultRecallMode'] ?? 'hybrid').toString();

        _agentConfig = Map<String, dynamic>.from(
          (agent['config'] as Map?) ?? const <String, dynamic>{},
        );
        _agentBooks = ((agent['books'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _agentEntries = ((agent['entries'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _auxConfig = auxCfg;
        _savedModels = ((aux['savedModels'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _officialModels = ((aux['officialModels'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _syncAuxControllers(Map<String, dynamic> cfg) {
    final ext = Map<String, dynamic>.from(cfg['extractModel'] as Map? ?? {});
    final rec = Map<String, dynamic>.from(cfg['recallModel'] as Map? ?? {});
    final emb = Map<String, dynamic>.from(cfg['embedding'] as Map? ?? {});
    final rrk = Map<String, dynamic>.from(cfg['rerank'] as Map? ?? {});
    _extractUrlCtrl.text = (ext['baseUrl'] ?? '').toString();
    _extractKeyCtrl.text = '';
    _extractModelCtrl.text = (ext['model'] ?? '').toString();
    _recallUrlCtrl.text = (rec['baseUrl'] ?? '').toString();
    _recallKeyCtrl.text = '';
    _recallModelCtrl.text = (rec['model'] ?? '').toString();
    _embUrlCtrl.text =
        (emb['baseUrl'] ?? 'https://api.siliconflow.cn/v1/embeddings')
            .toString();
    _embKeyCtrl.text = '';
    _embModelCtrl.text =
        (emb['model'] ?? 'Qwen/Qwen3-Embedding-8B').toString();
    _rerankUrlCtrl.text =
        (rrk['baseUrl'] ?? 'https://api.siliconflow.cn/v1/rerank').toString();
    _rerankKeyCtrl.text = '';
    _rerankModelCtrl.text =
        (rrk['model'] ?? 'Qwen/Qwen3-Reranker-8B').toString();
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Colors.redAccent : null,
      ),
    );
  }

  Future<void> _saveVaultConfig(
    Map<String, dynamic> patch, {
    bool setAsDefault = false,
    String? toast,
  }) async {
    setState(() => _busy = true);
    try {
      final payload = <String, dynamic>{
        ...patch,
        if (setAsDefault) 'setAsDefault': true,
      };
      final res = await _api.putJson(
        '/api/chats/${widget.chatId}/memory-vault/config',
        payload,
      );
      if (!mounted) return;
      _changed = true;
      setState(() {
        _vaultConfig = Map<String, dynamic>.from(
          (res['config'] as Map?) ?? _vaultConfig,
        );
        _defaultRecallMode =
            (res['defaultRecallMode'] ?? _defaultRecallMode).toString();
      });
      if (toast != null) _snack(toast);
      if (res['needsBackfill'] == true && patch['recallMode'] != null) {
        final mode = patch['recallMode'].toString();
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('检测到历史纪要待补齐'),
            content: Text(
              mode == 'hybrid'
                  ? '部分已有纪要缺少「召回标签」，是否立即分批补齐（仅读取纪要行，极省额度）？'
                  : mode == 'classic'
                      ? '当前早期纪要较多，是否立即归并压缩进经典大总结？'
                      : '是否立即为已有纪要构建向量索引？',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('稍后再说'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('立即补齐'),
              ),
            ],
          ),
        );
        if (confirm == true && mounted) {
          await _runBackfill(mode);
        }
      }
    } catch (e) {
      _snack('保存失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runBackfill(String targetMode, {bool force = false}) async {
    setState(() => _busy = true);
    try {
      final res = await _api.postJson(
        '/api/chats/${widget.chatId}/memory-vault/backfill',
        {'targetMode': targetMode, 'forceRebuild': force},
        timeout: const Duration(seconds: 150),
      );
      _changed = true;
      _snack((res['message'] ?? '补齐完成').toString());
      await _loadAll();
    } catch (e) {
      _snack('补齐失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runManualExtract() async {
    setState(() => _busy = true);
    try {
      final res = await _api.postJson(
        '/api/chats/${widget.chatId}/memory-vault/extract',
        {'useLlm': true, 'respectSkipLatest': false},
        timeout: const Duration(seconds: 150),
      );
      _changed = true;
      final created = (res['created'] as num?)?.toInt() ?? 0;
      _snack(
        created > 0
            ? '已提取 $created 条新纪要${res['tablesUpdated'] == true ? '并同步更新多维表' : ''}'
            : '当前所有已完成楼层均已提取完毕',
      );
      await _loadAll();
    } catch (e) {
      _snack('手动填表失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runCompressContext() async {
    final keepN =
        (_vaultConfig['compactKeepRecentMessages'] as num?)?.toInt() ?? 10;
    final reserveTok =
        (_vaultConfig['reservePluginTokens'] as num?)?.toInt() ?? 0;
    setState(() => _busy = true);
    try {
      final res = await _api.postJson(
        '/api/chats/${widget.chatId}/memory-vault/compress-context',
        {
          'keepRecentMessages': keepN,
          'reservePluginTokens': reserveTok > 0 ? reserveTok : 6000,
          'useLlm': true,
          'enableCompactMode': true,
        },
        timeout: const Duration(seconds: 150),
      );
      _changed = true;
      _snack((res['message'] ?? '上下文压缩完成').toString());
      await _loadAll();
    } catch (e) {
      _snack('压缩失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runUncompressContext() async {
    setState(() => _busy = true);
    try {
      await _api.postJson(
        '/api/chats/${widget.chatId}/memory-vault/uncompress-context',
        {},
      );
      _changed = true;
      _snack('已恢复全部隐藏楼层可见并关闭紧凑压缩窗口');
      await _loadAll();
    } catch (e) {
      _snack('恢复失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportCheckpoint() async {
    setState(() => _busy = true);
    try {
      final res = await _api
          .getJson('/api/chats/${widget.chatId}/memory-vault/checkpoint');
      final pretty = const JsonEncoder.withIndent('  ')
          .convert(res['checkpoint'] ?? const {});
      await Clipboard.setData(ClipboardData(text: pretty));
      _snack('记忆快照 JSON 已复制到剪贴板，可在新会话「导入快照」无损搬家');
    } catch (e) {
      _snack('导出失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importCheckpoint() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入记忆快照（数据搬家）'),
        content: SizedBox(
          width: 460,
          child: TextField(
            controller: ctrl,
            minLines: 5,
            maxLines: 10,
            decoration: const InputDecoration(
              hintText: '粘贴之前导出的 moyu_tavern_memory_checkpoint_v1 JSON',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('覆盖导入'),
          ),
        ],
      ),
    );
    final raw = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || raw.isEmpty) return;
    setState(() => _busy = true);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw Exception('无效 JSON 对象');
      }
      final res = await _api.postJson(
        '/api/chats/${widget.chatId}/memory-vault/checkpoint/import',
        {'checkpoint': decoded, 'replaceExisting': true},
      );
      _changed = true;
      _snack('已无损导入 ${res['importedEntries'] ?? 0} 条剧情纪要与表格配置');
      await _loadAll();
    } catch (e) {
      _snack('导入失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editEntryDialog([Map<String, dynamic>? existing]) async {
    final titleCtrl =
        TextEditingController(text: (existing?['title'] ?? '').toString());
    final sumCtrl =
        TextEditingController(text: (existing?['summary'] ?? '').toString());
    final tagsCtrl = TextEditingController(
      text: ((existing?['recallTags'] as List?) ?? const []).join(', '),
    );
    final entsCtrl = TextEditingController(
      text: ((existing?['entities'] as List?) ?? const []).join(', '),
    );
    var importance = (existing?['importance'] as num?)?.toInt() ?? 3;
    var locked = existing?['locked'] == true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(existing == null ? '新增剧情纪要' : '编辑纪要 #${existing['entryIndex']}'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: '事件标题'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: sumCtrl,
                    minLines: 3,
                    maxLines: 6,
                    decoration: const InputDecoration(labelText: '精炼剧情纪要'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: tagsCtrl,
                    decoration: const InputDecoration(
                      labelText: '隐藏召回标签（逗号分隔，注入正文时自动隐藏）',
                      hintText: '人物:卡蜜拉, 地点:钟楼, 物品:银钥匙',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: entsCtrl,
                    decoration: const InputDecoration(
                      labelText: '核心实体（用于事件图谱扩散，逗号分隔）',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text('重要度：$importance / 5'),
                      Expanded(
                        child: Slider(
                          value: importance.toDouble(),
                          min: 1,
                          max: 5,
                          divisions: 4,
                          onChanged: (v) =>
                              setDlg(() => importance = v.round()),
                        ),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('锁定此纪要（自动提取与回滚不覆盖）'),
                    value: locked,
                    onChanged: (v) => setDlg(() => locked = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    final summary = sumCtrl.text.trim();
    final tags = tagsCtrl.text
        .replaceAll('，', ',')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final ents = entsCtrl.text
        .replaceAll('，', ',')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    titleCtrl.dispose();
    sumCtrl.dispose();
    tagsCtrl.dispose();
    entsCtrl.dispose();

    if (saved != true || title.isEmpty || summary.isEmpty) return;
    setState(() => _busy = true);
    try {
      final body = {
        'title': title,
        'summary': summary,
        'recallTags': tags,
        'entities': ents,
        'importance': importance,
        'locked': locked,
      };
      if (existing == null) {
        await _api.postJson(
          '/api/chats/${widget.chatId}/memory-vault/entries',
          body,
        );
      } else {
        await _api.patchJson(
          '/api/chats/${widget.chatId}/memory-vault/entries/${existing['id']}',
          body,
        );
      }
      _changed = true;
      await _loadAll();
    } catch (e) {
      _snack('保存纪要失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteEntry(String entryId) async {
    setState(() => _busy = true);
    try {
      await _api.deleteJson(
        '/api/chats/${widget.chatId}/memory-vault/entries/$entryId',
      );
      _changed = true;
      await _loadAll();
    } catch (e) {
      _snack('删除失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveTables(List<Map<String, dynamic>> tables) async {
    setState(() => _busy = true);
    try {
      final res = await _api.putJson(
        '/api/chats/${widget.chatId}/memory-vault/tables',
        {'tables': tables},
      );
      _changed = true;
      setState(() {
        _vaultConfig['customTables'] = res['customTables'] ?? tables;
      });
      _snack('多维记忆表已保存');
    } catch (e) {
      _snack('保存表格失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAgentConfig(Map<String, dynamic> patch) async {
    setState(() => _busy = true);
    try {
      final res = await _api.putJson(
        '/api/chats/${widget.chatId}/agent-worldbook/config',
        patch,
      );
      _changed = true;
      setState(() {
        _agentConfig = Map<String, dynamic>.from(
          (res['config'] as Map?) ?? _agentConfig,
        );
      });
    } catch (e) {
      _snack('更新语义世界书配置失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runSkillize({bool selectedOnly = false, bool force = false}) async {
    setState(() => _busy = true);
    try {
      final res = await _api.postJson(
        '/api/chats/${widget.chatId}/agent-worldbook/skillize',
        {
          if (selectedOnly && _selectedSkillKeys.isNotEmpty)
            'entryKeys': _selectedSkillKeys.toList(),
          'forceOverwrite': force,
        },
        timeout: const Duration(seconds: 150),
      );
      _changed = true;
      final stats = (res['stats'] as Map?) ?? const {};
      _snack(
        'Skill 化完成：更新 ${stats['updated'] ?? 0} 条，跳过 ${stats['skipped'] ?? 0} 条',
      );
      await _loadAll();
    } catch (e) {
      _snack('Skill 化失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editEntrySkillDialog(Map<String, dynamic> entry) async {
    final sumCtrl =
        TextEditingController(text: (entry['skillSummary'] ?? '').toString());
    final trigCtrl =
        TextEditingController(text: (entry['triggerWhen'] ?? '').toString());
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('编辑 Skill 元数据 · ${entry['title']}'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: sumCtrl,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Skill 描述（这条设定讲什么）',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: trigCtrl,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '触发时机（昵称、外号、代称或何种语境下激活）',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'clear'),
            child: const Text('清除 Skill', style: TextStyle(color: Colors.redAccent)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('保存（手动锁定不覆盖）'),
          ),
        ],
      ),
    );
    final sVal = sumCtrl.text.trim();
    final tVal = trigCtrl.text.trim();
    sumCtrl.dispose();
    trigCtrl.dispose();
    if (action == null) return;
    setState(() => _busy = true);
    try {
      await _api.putJson(
        '/api/chats/${widget.chatId}/agent-worldbook/entry-skill',
        {
          'bookId': entry['bookId'],
          'entryId': entry['entryId'],
          'skillSummary': action == 'clear' ? '' : sVal,
          'triggerWhen': action == 'clear' ? '' : tVal,
        },
      );
      _changed = true;
      await _loadAll();
    } catch (e) {
      _snack('保存 Skill 失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAuxConfig() async {
    setState(() => _busy = true);
    try {
      final ext = Map<String, dynamic>.from(_auxConfig['extractModel'] as Map? ?? {});
      final rec = Map<String, dynamic>.from(_auxConfig['recallModel'] as Map? ?? {});
      final emb = Map<String, dynamic>.from(_auxConfig['embedding'] as Map? ?? {});
      final rrk = Map<String, dynamic>.from(_auxConfig['rerank'] as Map? ?? {});
      final payload = {
        'defaultRecallMode': _defaultRecallMode,
        'extractModel': {
          'channelMode': ext['channelMode'] ?? 'follow',
          'savedModelId': (ext['savedModelId'] ?? '').toString(),
          'officialModelId': (ext['officialModelId'] ?? '').toString(),
          'baseUrl': _extractUrlCtrl.text.trim(),
          if (_extractKeyCtrl.text.trim().isNotEmpty)
            'apiKey': _extractKeyCtrl.text.trim(),
          'model': _extractModelCtrl.text.trim(),
        },
        'recallModel': {
          'channelMode': rec['channelMode'] ?? 'follow',
          'savedModelId': (rec['savedModelId'] ?? '').toString(),
          'officialModelId': (rec['officialModelId'] ?? '').toString(),
          'baseUrl': _recallUrlCtrl.text.trim(),
          if (_recallKeyCtrl.text.trim().isNotEmpty)
            'apiKey': _recallKeyCtrl.text.trim(),
          'model': _recallModelCtrl.text.trim(),
        },
        'embedding': {
          'enabled': emb['enabled'] == true,
          'baseUrl': _embUrlCtrl.text.trim(),
          if (_embKeyCtrl.text.trim().isNotEmpty)
            'apiKey': _embKeyCtrl.text.trim(),
          'model': _embModelCtrl.text.trim(),
        },
        'rerank': {
          'enabled': rrk['enabled'] == true,
          'baseUrl': _rerankUrlCtrl.text.trim(),
          if (_rerankKeyCtrl.text.trim().isNotEmpty)
            'apiKey': _rerankKeyCtrl.text.trim(),
          'model': _rerankModelCtrl.text.trim(),
        },
      };
      final res = await _api.putJson('/api/memory/aux-config', payload);
      _changed = true;
      final updated = Map<String, dynamic>.from(res['config'] as Map? ?? {});
      _syncAuxControllers(updated);
      setState(() => _auxConfig = updated);
      _snack('记忆辅助模型与向量/重排配置已保存');
    } catch (e) {
      _snack('保存配置失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testAuxTarget(String target) async {
    setState(() => _busy = true);
    try {
      final res = await _api.postJson(
        '/api/memory/aux-config/test',
        {'target': target},
        timeout: const Duration(seconds: 30),
      );
      _snack((res['message'] ?? '连通成功').toString());
    } catch (e) {
      _snack('测试失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final radius = widget.asDialog
        ? BorderRadius.circular(22)
        : const BorderRadius.vertical(top: Radius.circular(24));
    return Container(
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: radius,
        border: Border.all(
          color: widget.accentColor.withOpacityCompat(0.28),
        ),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            automaticallyImplyLeading: false,
            titleSpacing: 16,
            title: Row(
              children: [
                Icon(Icons.auto_awesome_motion_rounded,
                    color: widget.accentColor, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '记忆工坊 · ${widget.characterName}',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      Text(
                        '五种召回模式 · 上下文压缩与导演插件协同 · AI 语义世界书',
                        style: TextStyle(
                          fontSize: 11.2,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              IconButton(
                tooltip: '刷新数据',
                onPressed: _busy ? null : _loadAll,
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context, _changed),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
            bottom: TabBar(
              controller: _tabCtrl,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              indicatorColor: widget.accentColor,
              labelColor: widget.accentColor,
              unselectedLabelColor: tokens.secondaryText,
              tabs: const [
                Tab(text: '召回与压缩'),
                Tab(text: '纪要与多维表'),
                Tab(text: 'AI 语义世界书'),
                Tab(text: '辅助模型与向量'),
              ],
            ),
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('加载失败：$_error'),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: _loadAll,
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : TabBarView(
                      controller: _tabCtrl,
                      children: [
                        _buildOverviewAndCompressTab(tokens),
                        _buildEntriesAndTablesTab(tokens),
                        _buildAgentWorldbookTab(tokens),
                        _buildAuxModelsTab(tokens),
                      ],
                    ),
        ),
      ),
    );
  }

  Widget _buildOverviewAndCompressTab(TavernThemeTokens tokens) {
    final curMode = (_vaultConfig['recallMode'] ?? 'hybrid').toString();
    final compactOn = _vaultConfig['compactContextEnabled'] == true;
    final keepMsgs =
        (_vaultConfig['compactKeepRecentMessages'] as num?)?.toInt() ?? 10;
    final reserveTok =
        (_vaultConfig['reservePluginTokens'] as num?)?.toInt() ?? 0;
    final autoExtract = _vaultConfig['autoExtract'] == true;
    final interval = (_vaultConfig['extractInterval'] as num?)?.toInt() ?? 2;
    final skipLatest = (_vaultConfig['skipLatestTurns'] as num?)?.toInt() ?? 1;

    final totalMsgs = (_vaultStats['totalMessages'] as num?)?.toInt() ?? 0;
    final hiddenMsgs = (_vaultStats['hiddenMessages'] as num?)?.toInt() ?? 0;
    final activeTok =
        (_vaultStats['activeHistoryTokens'] as num?)?.toInt() ?? 0;
    final hiddenTok =
        (_vaultStats['hiddenHistoryTokens'] as num?)?.toInt() ?? 0;
    final entryCount = (_vaultStats['entryCount'] as num?)?.toInt() ?? 0;

    const modes = [
      ('hybrid', '混合算法召回', '推荐 · 0 额外费', '隐藏召回标签 + 本地5路打分 + 图谱扩散 + MMR去重'),
      ('classic', '经典表格模式', '稳定 · 省心', '早期压大总结 + 最近15条纪要常驻静态区'),
      ('vector', '向量表格模式', '语义高速', 'Embedding + Rerank 语义召回 Top-30'),
      ('llm_logic', 'LLM 逻辑召回', '因果精推', '正文前轻量模型通读纪要目录按因果伏笔精选'),
      ('crossfire', '交火模式', '千楼高精', '保底最近50条 + 粗筛重排200目录 → LLM精选'),
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        // 统计概览条
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _statPill(tokens, '总楼层', '$totalMsgs 条'),
            _statPill(tokens, '已压缩隐藏', '$hiddenMsgs 条 (省 ~$hiddenTok tok)'),
            _statPill(tokens, '活跃历史', '~$activeTok tok'),
            _statPill(tokens, '结构化纪要', '$entryCount 条'),
          ],
        ),
        const SizedBox(height: 14),

        // 上下文压缩 & 导演插件协同卡片（直击用户核心痛点）
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: widget.accentColor.withOpacityCompat(tokens.isDark ? 0.12 : 0.07),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: widget.accentColor.withOpacityCompat(0.32),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.compress_rounded,
                      color: widget.accentColor, size: 19),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '上下文压缩 & 导演插件协同（防爆窗）',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '使用 NDE 故事生态等导演插件时，一键将早期旧楼层压缩入记忆库并隐藏（聊天界面仍可查阅，不发给正文与插件），瞬间释放上下文 Token。',
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('启用紧凑正文窗口（0TK 压缩思路）'),
                subtitle: Text('仅发送最近 $keepMsgs 条完整正文，更早剧情全由记忆库按需召回'),
                value: compactOn,
                onChanged: _busy
                    ? null
                    : (v) => _saveVaultConfig(
                          {'compactContextEnabled': v},
                          toast: v ? '已启用紧凑正文窗口' : '已关闭紧凑正文窗口',
                        ),
              ),
              Row(
                children: [
                  Text('保留完整正文：$keepMsgs 条',
                      style: TextStyle(fontSize: 12.2, color: tokens.primaryText)),
                  Expanded(
                    child: Slider(
                      value: keepMsgs.toDouble().clamp(4, 40),
                      min: 4,
                      max: 40,
                      divisions: 18,
                      onChanged: (v) => setState(() =>
                          _vaultConfig['compactKeepRecentMessages'] = v.round()),
                      onChangeEnd: (v) => _saveVaultConfig(
                        {'compactKeepRecentMessages': v.round()},
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  Text(
                    '导演/插件预算预留：${reserveTok == 0 ? "自动" : "${(reserveTok / 1000).toStringAsFixed(0)}K tok"}',
                    style: TextStyle(fontSize: 12.2, color: tokens.primaryText),
                  ),
                  Expanded(
                    child: Slider(
                      value: reserveTok.toDouble().clamp(0, 32000),
                      min: 0,
                      max: 32000,
                      divisions: 16,
                      onChanged: (v) => setState(
                          () => _vaultConfig['reservePluginTokens'] = v.round()),
                      onChangeEnd: (v) => _saveVaultConfig(
                        {'reservePluginTokens': v.round()},
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _runCompressContext,
                    icon: const Icon(Icons.bolt_rounded, size: 17),
                    label: const Text('一键压缩旧楼层释放上下文'),
                  ),
                  if (hiddenMsgs > 0 || compactOn)
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _runUncompressContext,
                      icon: const Icon(Icons.unfold_more_rounded, size: 17),
                      label: Text('展开全部隐藏楼层 ($hiddenMsgs)'),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 五种召回模式选择
        Row(
          children: [
            Text(
              '记忆召回模式（按当前会话独立保存）',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _saveVaultConfig(
                        {'recallMode': curMode},
                        setAsDefault: true,
                        toast: '已将当前模式设为所有新对话默认偏好',
                      ),
              icon: Icon(
                _defaultRecallMode == curMode
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
                size: 16,
                color: Colors.amber,
              ),
              label: Text(
                _defaultRecallMode == curMode ? '已是新对话默认' : '星标设为默认',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ...modes.map((m) {
          final selected = curMode == m.$1;
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _busy || selected
                  ? null
                  : () => _saveVaultConfig(
                        {'recallMode': m.$1},
                        toast: '已切换为「${m.$2}」',
                      ),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: selected
                      ? widget.accentColor.withOpacityCompat(0.14)
                      : tokens.surfaceGlass,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected
                        ? widget.accentColor
                        : tokens.glassBorder,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color: selected ? widget.accentColor : tokens.secondaryText,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                m.$2,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: widget.accentColor.withOpacityCompat(0.16),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  m.$3,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: widget.accentColor,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            m.$4,
                            style: TextStyle(
                              fontSize: 11.8,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),

        const SizedBox(height: 10),
        // 自动填表与防重 Roll 规则
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '后台自动填表 & 防重 Roll 保护',
                style: TextStyle(
                  fontSize: 13.8,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('开启自动结构化填表'),
                subtitle: const Text('按设定间隔在后台用辅助模型自动提取纪要与多维表'),
                value: autoExtract,
                onChanged: _busy
                    ? null
                    : (v) => _saveVaultConfig({'autoExtract': v}),
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('填表频率：',
                      style: TextStyle(fontSize: 12.2, color: tokens.secondaryText)),
                  for (final n in [1, 2, 3, 5])
                    ChoiceChip(
                      label: Text('每 $n 轮'),
                      selected: interval == n,
                      visualDensity: VisualDensity.compact,
                      onSelected: _busy
                          ? null
                          : (_) => _saveVaultConfig({'extractInterval': n}),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('跳过最新楼层（防重 Roll）：',
                      style: TextStyle(fontSize: 12.2, color: tokens.secondaryText)),
                  for (final s in [0, 1, 2])
                    ChoiceChip(
                      label: Text(s == 0 ? '0（即时）' : '$s 轮（推荐）'),
                      selected: skipLatest == s,
                      visualDensity: VisualDensity.compact,
                      onSelected: _busy
                          ? null
                          : (_) => _saveVaultConfig({'skipLatestTurns': s}),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _runManualExtract,
                    icon: const Icon(Icons.playlist_add_check_rounded, size: 17),
                    label: const Text('立即手动填表'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _runBackfill(curMode),
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                    label: Text(
                      curMode == 'hybrid'
                          ? '补齐缺失召回标签'
                          : curMode == 'classic'
                              ? '归并经典大总结'
                              : '构建向量索引',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _exportCheckpoint,
                    icon: const Icon(Icons.upload_rounded, size: 16),
                    label: const Text('导出快照'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _importCheckpoint,
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: const Text('导入搬家'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEntriesAndTablesTab(TavernThemeTokens tokens) {
    final tables = ((_vaultConfig['customTables'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            children: [
              SegmentedButton<int>(
                segments: [
                  ButtonSegment(
                    value: 0,
                    label: Text('剧情纪要 (${_entries.length})'),
                  ),
                  ButtonSegment(
                    value: 1,
                    label: Text('多维档案表 (${tables.length})'),
                  ),
                ],
                selected: {_dataSubTab},
                onSelectionChanged: (s) => setState(() => _dataSubTab = s.first),
              ),
              const Spacer(),
              if (_dataSubTab == 0)
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _editEntryDialog(),
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('新增纪要'),
                )
              else
                FilledButton.tonalIcon(
                  onPressed: _busy
                      ? null
                      : () async {
                          final newTables = List<Map<String, dynamic>>.from(tables);
                          newTables.add({
                            'id': 'tbl_custom_${DateTime.now().millisecondsSinceEpoch}',
                            'name': '自定义档案 ${newTables.length + 1}',
                            'description': '自定义剧情记录表',
                            'enabled': true,
                            'injectMode': 'dynamic',
                            'updateInterval': 0,
                            'maxSendRows': 20,
                            'columns': [
                              {'key': 'name', 'label': '名称'},
                              {'key': 'detail', 'label': '详情'},
                              {'key': 'state', 'label': '状态'},
                            ],
                            'rows': <Map<String, dynamic>>[],
                          });
                          await _saveTables(newTables);
                          setState(() => _selectedTableIdx = newTables.length - 1);
                        },
                  icon: const Icon(Icons.add_box_outlined, size: 16),
                  label: const Text('新增自定义表'),
                ),
            ],
          ),
        ),
        Expanded(
          child: _dataSubTab == 0
              ? _entries.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '暂无结构化纪要。点击「立即手动填表」「一键压缩旧楼层」或右上角「新增纪要」即可开始。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: tokens.secondaryText),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                      itemCount: _entries.length,
                      itemBuilder: (ctx, idx) {
                        final e = _entries[idx];
                        final tags =
                            ((e['recallTags'] as List?) ?? const []).cast<dynamic>();
                        final locked = e['locked'] == true;
                        return Card(
                          color: tokens.surfaceGlass,
                          margin: const EdgeInsets.only(bottom: 10),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: widget.accentColor
                                            .withOpacityCompat(0.16),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '#${e['entryIndex']}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: widget.accentColor,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        (e['title'] ?? '').toString(),
                                        style: TextStyle(
                                          fontSize: 13.8,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                    if (locked)
                                      const Padding(
                                        padding: EdgeInsets.only(right: 4),
                                        child: Icon(Icons.lock_rounded,
                                            size: 15, color: Colors.amber),
                                      ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      tooltip: '编辑纪要',
                                      onPressed: () => _editEntryDialog(e),
                                      icon: const Icon(Icons.edit_outlined, size: 17),
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      tooltip: '删除',
                                      onPressed: () =>
                                          _deleteEntry(e['id'].toString()),
                                      icon: const Icon(Icons.delete_outline_rounded,
                                          size: 17, color: Colors.redAccent),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  (e['summary'] ?? '').toString(),
                                  style: TextStyle(
                                    fontSize: 12.6,
                                    color: tokens.primaryText,
                                    height: 1.45,
                                  ),
                                ),
                                if (tags.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: tags
                                        .map(
                                          (t) => Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: tokens.surfaceElevated,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: Border.all(
                                                  color: tokens.glassBorder),
                                            ),
                                            child: Text(
                                              t.toString(),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    )
              : _buildTablesEditor(tokens, tables),
        ),
      ],
    );
  }

  Widget _buildTablesEditor(
      TavernThemeTokens tokens, List<Map<String, dynamic>> tables) {
    if (tables.isEmpty) {
      return const Center(child: Text('暂无记忆表'));
    }
    final safeIdx = _selectedTableIdx.clamp(0, tables.length - 1);
    final tbl = tables[safeIdx];
    final cols = ((tbl['columns'] as List?) ?? const [])
        .whereType<Map>()
        .map((c) => Map<String, dynamic>.from(c))
        .toList();
    final rows = ((tbl['rows'] as List?) ?? const [])
        .whereType<Map>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: List.generate(tables.length, (i) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text('${tables[i]['name']} (${((tables[i]['rows'] as List?) ?? const []).length})'),
                  selected: i == safeIdx,
                  onSelected: (_) => setState(() => _selectedTableIdx = i),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                (tbl['description'] ?? '').toString(),
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
            ),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      final ctrls = {
                        for (final c in cols)
                          c['key'].toString(): TextEditingController(),
                      };
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: Text('新增「${tbl['name']}」行'),
                          content: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: cols
                                  .map(
                                    (c) => Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: TextField(
                                        controller: ctrls[c['key'].toString()],
                                        decoration: InputDecoration(
                                          labelText: c['label'].toString(),
                                        ),
                                      ),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('添加'),
                            ),
                          ],
                        ),
                      );
                      final cells = {
                        for (final c in cols)
                          c['key'].toString():
                              ctrls[c['key'].toString()]!.text.trim(),
                      };
                      for (final ctrl in ctrls.values) {
                        ctrl.dispose();
                      }
                      if (ok != true) return;
                      final nextTables = tables
                          .map((t) => Map<String, dynamic>.from(t))
                          .toList();
                      final nextRows = List<Map<String, dynamic>>.from(rows)
                        ..add({
                          'id': 'r_${DateTime.now().millisecondsSinceEpoch}',
                          'locked': false,
                          'cells': cells,
                        });
                      nextTables[safeIdx]['rows'] = nextRows;
                      await _saveTables(nextTables);
                    },
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('新增一行'),
            ),
          ],
        ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                '该表暂无记录，开启自动填表或点击右上角「新增一行」录入。',
                style: TextStyle(color: tokens.secondaryText, fontSize: 12.5),
              ),
            ),
          )
        else
          ...List.generate(rows.length, (rIdx) {
            final r = rows[rIdx];
            final cells = Map<String, dynamic>.from(r['cells'] as Map? ?? {});
            final locked = r['locked'] == true;
            return Card(
              color: tokens.surfaceGlass,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                title: Text(
                  cols
                      .map((c) => '${c['label']}：${cells[c['key']] ?? "-"}')
                      .join('  |  '),
                  style: TextStyle(fontSize: 12.6, color: tokens.primaryText),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: locked ? '解锁' : '锁定（防 AI 覆写）',
                      icon: Icon(
                        locked ? Icons.lock_rounded : Icons.lock_open_rounded,
                        size: 17,
                        color: locked ? Colors.amber : tokens.secondaryText,
                      ),
                      onPressed: _busy
                          ? null
                          : () async {
                              final nextTables = tables
                                  .map((t) => Map<String, dynamic>.from(t))
                                  .toList();
                              final nextRows = rows
                                  .map((x) => Map<String, dynamic>.from(x))
                                  .toList();
                              nextRows[rIdx]['locked'] = !locked;
                              nextTables[safeIdx]['rows'] = nextRows;
                              await _saveTables(nextTables);
                            },
                    ),
                    IconButton(
                      tooltip: '删除此行',
                      icon: const Icon(Icons.delete_outline_rounded,
                          size: 17, color: Colors.redAccent),
                      onPressed: _busy
                          ? null
                          : () async {
                              final nextTables = tables
                                  .map((t) => Map<String, dynamic>.from(t))
                                  .toList();
                              final nextRows = rows
                                  .map((x) => Map<String, dynamic>.from(x))
                                  .toList()
                                ..removeAt(rIdx);
                              nextTables[safeIdx]['rows'] = nextRows;
                              await _saveTables(nextTables);
                            },
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildAgentWorldbookTab(TavernThemeTokens tokens) {
    final mode = (_agentConfig['mode'] ?? 'off').toString();
    final scopeMode = (_agentConfig['scopeMode'] ?? 'character').toString();
    final selectedBookIds =
        ((_agentConfig['selectedWorldbookIds'] as List?) ?? const [])
            .map((e) => e.toString())
            .toSet();
    final maxTok = (_agentConfig['maxTokenBudget'] as num?)?.toInt() ?? 4000;
    final lastDec = Map<String, dynamic>.from(
      (_agentConfig['lastDecision'] as Map?) ?? const {},
    );
    final greenEntries = _agentEntries.where((e) {
      if (e['isConstant'] == true) return false;
      if (_agentSearch.trim().isEmpty) return true;
      final q = _agentSearch.trim().toLowerCase();
      return (e['title'] ?? '').toString().toLowerCase().contains(q) ||
          (e['bookTitle'] ?? '').toString().toLowerCase().contains(q) ||
          (e['keywords'] ?? '').toString().toLowerCase().contains(q);
    }).toList();
    final skillizedCnt =
        greenEntries.where((e) => e['hasSkill'] == true).length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '原生 AI 语义世界书（零侵入 · 不禁用原条目）',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '仅管理已启用的绿灯条目。用 LLM 语义理解替代死关键词，角色昵称、缩写、代称与隐喻场景都能准确唤醒；超时自动平滑回退原生关键词。',
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'off', label: Text('原生关键词')),
                  ButtonSegment(value: 'observe', label: Text('仅观察对照')),
                  ButtonSegment(value: 'takeover', label: Text('语义接管')),
                ],
                selected: {mode},
                onSelectionChanged: _busy
                    ? null
                    : (s) => _saveAgentConfig({'mode': s.first}),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('作用范围：',
                      style: TextStyle(fontSize: 12.2, color: tokens.secondaryText)),
                  ChoiceChip(
                    label: const Text('跟随角色卡全部世界书'),
                    selected: scopeMode == 'character',
                    visualDensity: VisualDensity.compact,
                    onSelected: _busy
                        ? null
                        : (_) => _saveAgentConfig({'scopeMode': 'character'}),
                  ),
                  ChoiceChip(
                    label: const Text('手动勾选世界书'),
                    selected: scopeMode == 'manual',
                    visualDensity: VisualDensity.compact,
                    onSelected: _busy
                        ? null
                        : (_) => _saveAgentConfig({'scopeMode': 'manual'}),
                  ),
                ],
              ),
              if (scopeMode == 'manual' && _agentBooks.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _agentBooks.map((b) {
                    final bid = b['bookId'].toString();
                    final picked = selectedBookIds.contains(bid);
                    return FilterChip(
                      label: Text('${b['bookTitle']} (${b['greenCount']})'),
                      selected: picked,
                      visualDensity: VisualDensity.compact,
                      onSelected: _busy
                          ? null
                          : (v) {
                              final next = Set<String>.from(selectedBookIds);
                              if (v) {
                                next.add(bid);
                              } else {
                                next.remove(bid);
                              }
                              _saveAgentConfig({
                                'scopeMode': 'manual',
                                'selectedWorldbookIds': next.toList(),
                              });
                            },
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('绿灯最大 Token 预算：$maxTok',
                      style: TextStyle(fontSize: 12.2, color: tokens.primaryText)),
                  Expanded(
                    child: Slider(
                      value: maxTok.toDouble().clamp(500, 16000),
                      min: 500,
                      max: 16000,
                      divisions: 31,
                      onChanged: (v) => setState(
                          () => _agentConfig['maxTokenBudget'] = v.round()),
                      onChangeEnd: (v) =>
                          _saveAgentConfig({'maxTokenBudget': v.round()}),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _runSkillize(),
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: Text('一键 Skill 化 ($skillizedCnt/${greenEntries.length})'),
                  ),
                  if (_selectedSkillKeys.isNotEmpty)
                    FilledButton.tonal(
                      onPressed: _busy
                          ? null
                          : () => _runSkillize(selectedOnly: true, force: true),
                      child: Text('重做所选 (${_selectedSkillKeys.length})'),
                    ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            setState(() => _busy = true);
                            try {
                              await _api.postJson(
                                '/api/chats/${widget.chatId}/agent-worldbook/clear-skills',
                                {},
                              );
                              _snack('已清除全部 Skill 元数据');
                              await _loadAll();
                            } catch (e) {
                              _snack('清除失败：$e', error: true);
                            } finally {
                              if (mounted) setState(() => _busy = false);
                            }
                          },
                    child: const Text('清除 Skill 元数据'),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (lastDec.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: widget.accentColor.withOpacityCompat(0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: widget.accentColor.withOpacityCompat(0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '最近一次语义决策（${lastDec['mode'] ?? mode} · 候选 ${lastDec['candidateCount'] ?? 0} → 选中 ${lastDec['selectedCount'] ?? 0}）',
                  style: TextStyle(
                    fontSize: 12.4,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '依据：${lastDec['reason'] ?? '-'}',
                  style: TextStyle(fontSize: 11.8, color: tokens.secondaryText),
                ),
                if (((lastDec['selectedTitles'] as List?) ?? const []).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '唤醒词条：${(lastDec['selectedTitles'] as List).join('、')}',
                      style: TextStyle(fontSize: 11.8, color: widget.accentColor),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search_rounded, size: 18),
            hintText: '搜索绿灯世界书条目名、世界书名或关键词...',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          onChanged: (v) => setState(() => _agentSearch = v),
        ),
        const SizedBox(height: 8),
        if (_agentBooks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '当前范围共 ${_agentBooks.length} 本世界书，${greenEntries.length} 条可接管绿灯条目（常驻蓝灯不受影响）',
              style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
            ),
          ),
        ...greenEntries.map((e) {
          final key = e['key'].toString();
          final hasSkill = e['hasSkill'] == true;
          final checked = _selectedSkillKeys.contains(key);
          return Card(
            color: tokens.surfaceGlass,
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    value: checked,
                    visualDensity: VisualDensity.compact,
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _selectedSkillKeys.add(key);
                      } else {
                        _selectedSkillKeys.remove(key);
                      }
                    }),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${e['title']} · 《${e['bookTitle']}》',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: (hasSkill ? Colors.teal : Colors.grey)
                                    .withOpacityCompat(0.16),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                hasSkill
                                    ? (e['skillSource'] == 'manual'
                                        ? '手动 Skill'
                                        : '已 Skill 化')
                                    : '未 Skill 化',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: hasSkill
                                      ? Colors.tealAccent.shade400
                                      : tokens.secondaryText,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (hasSkill) ...[
                          const SizedBox(height: 4),
                          Text(
                            '简介：${e['skillSummary']}',
                            style: TextStyle(
                                fontSize: 11.8, color: tokens.primaryText),
                          ),
                          Text(
                            '触发时机：${e['triggerWhen']}',
                            style: TextStyle(
                                fontSize: 11.5, color: tokens.secondaryText),
                          ),
                        ] else
                          Text(
                            '关键词：${e['keywords']}（约 ${e['estimatedTokens']} tok）',
                            style: TextStyle(
                                fontSize: 11.5, color: tokens.secondaryText),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '编辑 Skill 元数据',
                    icon: const Icon(Icons.edit_note_rounded, size: 19),
                    onPressed: () => _editEntrySkillDialog(e),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildAuxModelsTab(TavernThemeTokens tokens) {
    final ext = Map<String, dynamic>.from(_auxConfig['extractModel'] as Map? ?? {});
    final rec = Map<String, dynamic>.from(_auxConfig['recallModel'] as Map? ?? {});
    final emb = Map<String, dynamic>.from(_auxConfig['embedding'] as Map? ?? {});
    final rrk = Map<String, dynamic>.from(_auxConfig['rerank'] as Map? ?? {});

    final extMode = (ext['channelMode'] ?? 'follow').toString();
    final recMode = (rec['channelMode'] ?? 'follow').toString();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        _auxCard(
          tokens,
          title: '1. 填表辅助模型（后台结构化提取 & Skill 化专用）',
          subtitle: '推荐独立绑定便宜快速的 Flash / Lite 模型，避免占用昂贵正文主模型额度',
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in [
                  ('follow', '跟随主连接'),
                  if (_savedModels.isNotEmpty) ('saved', '已保存模型库'),
                  if (_officialModels.isNotEmpty) ('official', '官方模型'),
                  ('custom', '独立自定义 API'),
                ])
                  ChoiceChip(
                    label: Text(item.$2),
                    selected: extMode == item.$1,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _auxConfig['extractModel'] = {...ext, 'channelMode': item.$1};
                    }),
                  ),
              ],
            ),
            if (extMode == 'saved' && _savedModels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _savedModels.map((m) {
                  final mid = m['id'].toString();
                  return ChoiceChip(
                    label: Text('${m['name']} (${m['model']})'),
                    selected: (ext['savedModelId'] ?? '') == mid,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _auxConfig['extractModel'] = {...ext, 'savedModelId': mid};
                    }),
                  );
                }).toList(),
              ),
            ],
            if (extMode == 'official' && _officialModels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _officialModels.map((m) {
                  final mid = m['id'].toString();
                  return ChoiceChip(
                    label: Text('${m['displayName']}'),
                    selected: (ext['officialModelId'] ?? '') == mid,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _auxConfig['extractModel'] = {...ext, 'officialModelId': mid};
                    }),
                  );
                }).toList(),
              ),
            ],
            if (extMode == 'custom') ...[
              const SizedBox(height: 8),
              TextField(
                controller: _extractUrlCtrl,
                decoration: const InputDecoration(
                    labelText: 'Base URL', hintText: 'https://api.openai.com/v1', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _extractKeyCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: ext['hasApiKey'] == true
                      ? 'API Key（已保存 ${ext['apiKeyMasked']}，留空不修改）'
                      : 'API Key',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _extractModelCtrl,
                decoration: const InputDecoration(
                    labelText: '模型名称', hintText: '如 gemini-2.5-flash / deepseek-chat', isDense: true),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _busy ? null : () => _testAuxTarget('extract'),
                icon: const Icon(Icons.wifi_tethering_rounded, size: 16),
                label: const Text('测试填表模型连通性'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _auxCard(
          tokens,
          title: '2. 逻辑召回 / AI 语义世界书决策模型',
          subtitle: '用于 LLM 逻辑召回、交火模式二阶段精选与 Agent 世界书每轮语义决策',
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in [
                  ('follow', '跟随主连接'),
                  ('same_as_extract', '复用填表模型'),
                  if (_savedModels.isNotEmpty) ('saved', '已保存模型库'),
                  if (_officialModels.isNotEmpty) ('official', '官方模型'),
                  ('custom', '独立自定义 API'),
                ])
                  ChoiceChip(
                    label: Text(item.$2),
                    selected: recMode == item.$1,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _auxConfig['recallModel'] = {...rec, 'channelMode': item.$1};
                    }),
                  ),
              ],
            ),
            if (recMode == 'saved' && _savedModels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _savedModels.map((m) {
                  final mid = m['id'].toString();
                  return ChoiceChip(
                    label: Text('${m['name']} (${m['model']})'),
                    selected: (rec['savedModelId'] ?? '') == mid,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _auxConfig['recallModel'] = {...rec, 'savedModelId': mid};
                    }),
                  );
                }).toList(),
              ),
            ],
            if (recMode == 'official' && _officialModels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _officialModels.map((m) {
                  final mid = m['id'].toString();
                  return ChoiceChip(
                    label: Text('${m['displayName']}'),
                    selected: (rec['officialModelId'] ?? '') == mid,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _auxConfig['recallModel'] = {...rec, 'officialModelId': mid};
                    }),
                  );
                }).toList(),
              ),
            ],
            if (recMode == 'custom') ...[
              const SizedBox(height: 8),
              TextField(
                controller: _recallUrlCtrl,
                decoration: const InputDecoration(labelText: 'Base URL', isDense: true),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _recallKeyCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: rec['hasApiKey'] == true
                      ? 'API Key（已保存 ${rec['apiKeyMasked']}，留空不修改）'
                      : 'API Key',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _recallModelCtrl,
                decoration: const InputDecoration(labelText: '模型名称', isDense: true),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _busy ? null : () => _testAuxTarget('recall'),
                icon: const Icon(Icons.wifi_tethering_rounded, size: 16),
                label: const Text('测试召回模型连通性'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _auxCard(
          tokens,
          title: '3. Embedding & Rerank 服务（向量模式 / 交火模式可选）',
          subtitle: '兼容硅基流动 SiliconFlow、OpenAI Embeddings 及主流 Rerank 接口',
          children: [
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('启用外部 Embedding 向量模型'),
              value: emb['enabled'] == true,
              onChanged: (v) => setState(
                  () => _auxConfig['embedding'] = {...emb, 'enabled': v}),
            ),
            TextField(
              controller: _embUrlCtrl,
              decoration: const InputDecoration(labelText: 'Embedding URL', isDense: true),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _embKeyCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: emb['hasApiKey'] == true
                    ? 'Embedding Key（已保存 ${emb['apiKeyMasked']}）'
                    : 'Embedding API Key',
                isDense: true,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _embModelCtrl,
              decoration: const InputDecoration(labelText: 'Embedding 模型名', isDense: true),
            ),
            const Divider(height: 20),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('启用外部 Rerank 重排模型'),
              value: rrk['enabled'] == true,
              onChanged: (v) =>
                  setState(() => _auxConfig['rerank'] = {...rrk, 'enabled': v}),
            ),
            TextField(
              controller: _rerankUrlCtrl,
              decoration: const InputDecoration(labelText: 'Rerank URL', isDense: true),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _rerankKeyCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: rrk['hasApiKey'] == true
                    ? 'Rerank Key（已保存 ${rrk['apiKeyMasked']}）'
                    : 'Rerank API Key',
                isDense: true,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _rerankModelCtrl,
              decoration: const InputDecoration(labelText: 'Rerank 模型名', isDense: true),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      _embUrlCtrl.text = 'https://api.siliconflow.cn/v1/embeddings';
                      _embModelCtrl.text = 'Qwen/Qwen3-Embedding-8B';
                      _rerankUrlCtrl.text = 'https://api.siliconflow.cn/v1/rerank';
                      _rerankModelCtrl.text = 'Qwen/Qwen3-Reranker-8B';
                    });
                    _snack('已填入硅基流动推荐 Embedding / Rerank 端点与模型');
                  },
                  child: const Text('填入硅基流动模板'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _testAuxTarget('embedding'),
                  child: const Text('测试 Embedding'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _testAuxTarget('rerank'),
                  child: const Text('测试 Rerank'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _busy ? null : _saveAuxConfig,
          icon: const Icon(Icons.save_rounded, size: 18),
          label: const Text('保存全部辅助模型与向量设置'),
        ),
      ],
    );
  }

  Widget _statPill(TavernThemeTokens tokens, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label ',
              style: TextStyle(fontSize: 11.5, color: tokens.secondaryText)),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _auxCard(
    TavernThemeTokens tokens, {
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13.6,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}
