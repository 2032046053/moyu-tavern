import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/layout/tavern_adaptive_metrics.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/platform/desktop_file_io.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 用户独立正则规则模型（100% 兼容 SillyTavern Regex JSON 字段 + 作用域分离）
@immutable
class UserRegexScriptModel {
  const UserRegexScriptModel({
    required this.id,
    required this.scriptName,
    required this.findRegex,
    required this.replaceString,
    this.trimStrings = const <String>[],
    this.placement = const <int>[2],
    this.disabled = false,
    this.markdownOnly = true,
    this.promptOnly = false,
    this.substituteRegex = 0,
    this.minDepth,
    this.maxDepth,
    this.scope = 'global',
    this.characterId = '',
    this.source = 'user',
    this.isHtmlStatusWidget = false,
  });

  final String id;
  final String scriptName;
  final String findRegex;
  final String replaceString;
  final List<String> trimStrings;
  final List<int> placement;
  final bool disabled;
  final bool markdownOnly;
  final bool promptOnly;
  final int substituteRegex;
  final int? minDepth;
  final int? maxDepth;
  final String scope; // global | character
  final String characterId;
  final String source; // user | card
  final bool isHtmlStatusWidget;

  String get layerKey {
    if (markdownOnly && !promptOnly) return 'display';
    if (promptOnly && !markdownOnly) return 'prompt';
    return 'both';
  }

  String get layerLabel => switch (layerKey) {
        'display' => '仅展示层 (保缓存)',
        'prompt' => '仅提示词层',
        _ => '展示 + 提示词双层',
      };

  factory UserRegexScriptModel.fromJson(Map<String, dynamic> j) {
    final rawPlaces = j['placement'];
    final places = <int>[];
    if (rawPlaces is List) {
      for (final p in rawPlaces) {
        final v = (p as num?)?.toInt();
        if (v != null && (v == 1 || v == 2 || v == 5) && !places.contains(v)) {
          places.add(v);
        }
      }
    }
    if (places.isEmpty) places.add(2);
    final rawTrim = j['trimStrings'];
    final trims = rawTrim is List
        ? rawTrim
            .map((e) => (e ?? '').toString())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    return UserRegexScriptModel(
      id: (j['id'] ?? '').toString(),
      scriptName: (j['scriptName'] ?? '未命名正则').toString(),
      findRegex: (j['findRegex'] ?? '').toString(),
      replaceString: (j['replaceString'] ?? '').toString(),
      trimStrings: trims,
      placement: places,
      disabled: j['disabled'] == true,
      markdownOnly: j['markdownOnly'] == true,
      promptOnly: j['promptOnly'] == true,
      substituteRegex: (j['substituteRegex'] as num?)?.toInt() ?? 0,
      minDepth: (j['minDepth'] as num?)?.toInt(),
      maxDepth: (j['maxDepth'] as num?)?.toInt(),
      scope: (j['scope'] ?? 'global').toString() == 'character'
          ? 'character'
          : 'global',
      characterId: (j['characterId'] ?? '').toString(),
      source: (j['source'] ?? 'user').toString() == 'card' ? 'card' : 'user',
      isHtmlStatusWidget: j['isHtmlStatusWidget'] == true,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'scriptName': scriptName,
        'findRegex': findRegex,
        'replaceString': replaceString,
        'trimStrings': trimStrings,
        'placement': placement,
        'disabled': disabled,
        'markdownOnly': markdownOnly,
        'promptOnly': promptOnly,
        'substituteRegex': substituteRegex,
        'minDepth': minDepth,
        'maxDepth': maxDepth,
        'scope': scope,
        'characterId': scope == 'character' ? characterId : '',
        'source': source,
        'isHtmlStatusWidget': isHtmlStatusWidget,
      };

  UserRegexScriptModel copyWith({
    String? id,
    String? scriptName,
    String? findRegex,
    String? replaceString,
    List<String>? trimStrings,
    List<int>? placement,
    bool? disabled,
    bool? markdownOnly,
    bool? promptOnly,
    int? substituteRegex,
    int? minDepth,
    int? maxDepth,
    bool clearMinDepth = false,
    bool clearMaxDepth = false,
    String? scope,
    String? characterId,
    String? source,
    bool? isHtmlStatusWidget,
  }) {
    return UserRegexScriptModel(
      id: id ?? this.id,
      scriptName: scriptName ?? this.scriptName,
      findRegex: findRegex ?? this.findRegex,
      replaceString: replaceString ?? this.replaceString,
      trimStrings: trimStrings ?? this.trimStrings,
      placement: placement ?? this.placement,
      disabled: disabled ?? this.disabled,
      markdownOnly: markdownOnly ?? this.markdownOnly,
      promptOnly: promptOnly ?? this.promptOnly,
      substituteRegex: substituteRegex ?? this.substituteRegex,
      minDepth: clearMinDepth ? null : (minDepth ?? this.minDepth),
      maxDepth: clearMaxDepth ? null : (maxDepth ?? this.maxDepth),
      scope: scope ?? this.scope,
      characterId: characterId ?? this.characterId,
      source: source ?? this.source,
      isHtmlStatusWidget: isHtmlStatusWidget ?? this.isHtmlStatusWidget,
    );
  }
}

typedef RegexWorkshopLoadFn = Future<List<UserRegexScriptModel>> Function(
  String characterId,
);
typedef RegexWorkshopSaveFn = Future<List<UserRegexScriptModel>> Function(
  List<UserRegexScriptModel> scripts,
);
typedef RegexWorkshopImportFn = Future<
    ({int importedCount, int skippedDuplicates, List<UserRegexScriptModel> scripts})>
    Function({
  required String rawJson,
  required String scope,
  required String characterId,
});
typedef RegexWorkshopTestFn = Future<Map<String, dynamic>> Function({
  required String sampleText,
  required List<UserRegexScriptModel> scripts,
  required int placement,
  required String charName,
  required String userName,
});

/// 打开独立「正则工坊」弹窗（支持全局/角色作用域、展示层与提示词层分离、SillyTavern JSON 导入导出与实时双通道测试）
Future<void> showRegexWorkshopDialog({
  required BuildContext context,
  required String characterId,
  required String characterName,
  required String userName,
  required Color accentColor,
  String initialScopeFilter = 'all',
  RegexWorkshopLoadFn? onLoadScripts,
  RegexWorkshopSaveFn? onSaveScripts,
  RegexWorkshopImportFn? onImportScripts,
  RegexWorkshopTestFn? onTestScripts,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _RegexWorkshopDialog(
      characterId: characterId,
      characterName: characterName,
      userName: userName,
      accentColor: accentColor,
      initialScopeFilter: initialScopeFilter,
      onLoadScripts: onLoadScripts ?? _defaultLoadScripts,
      onSaveScripts: onSaveScripts ?? _defaultSaveScripts,
      onImportScripts: onImportScripts ?? _defaultImportScripts,
      onTestScripts: onTestScripts ?? _defaultTestScripts,
    ),
  );
}

Future<List<UserRegexScriptModel>> _defaultLoadScripts(
  String characterId,
) async {
  if (!TavernApiClient.instance.hasToken) return const <UserRegexScriptModel>[];
  final res = await TavernApiClient.instance.getJson(
    '/api/regex-scripts?characterId=${Uri.encodeQueryComponent(characterId)}',
  );
  final raw = res['scripts'];
  if (raw is! List) return const <UserRegexScriptModel>[];
  return raw
      .whereType<Map>()
      .map((e) => UserRegexScriptModel.fromJson(Map<String, dynamic>.from(e)))
      .toList();
}

Future<List<UserRegexScriptModel>> _defaultSaveScripts(
  List<UserRegexScriptModel> scripts,
) async {
  final res = await TavernApiClient.instance.putJson(
    '/api/regex-scripts',
    <String, dynamic>{
      'scripts': scripts.map((s) => s.toJson()).toList(),
    },
  );
  final raw = res['scripts'];
  if (raw is! List) return scripts;
  return raw
      .whereType<Map>()
      .map((e) => UserRegexScriptModel.fromJson(Map<String, dynamic>.from(e)))
      .toList();
}

Future<
    ({
      int importedCount,
      int skippedDuplicates,
      List<UserRegexScriptModel> scripts,
    })> _defaultImportScripts({
  required String rawJson,
  required String scope,
  required String characterId,
}) async {
  final res = await TavernApiClient.instance.postJson(
    '/api/regex-scripts/import',
    <String, dynamic>{
      'content': rawJson,
      'scope': scope,
      'characterId': scope == 'character' ? characterId : '',
    },
  );
  final raw = res['scripts'];
  final list = raw is List
      ? raw
          .whereType<Map>()
          .map(
            (e) => UserRegexScriptModel.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList()
      : const <UserRegexScriptModel>[];
  return (
    importedCount: (res['importedCount'] as num?)?.toInt() ?? 0,
    skippedDuplicates: (res['skippedDuplicates'] as num?)?.toInt() ?? 0,
    scripts: list,
  );
}

Future<Map<String, dynamic>> _defaultTestScripts({
  required String sampleText,
  required List<UserRegexScriptModel> scripts,
  required int placement,
  required String charName,
  required String userName,
}) async {
  return TavernApiClient.instance.postJson(
    '/api/regex-scripts/test',
    <String, dynamic>{
      'sampleText': sampleText,
      'scripts': scripts.map((s) => s.toJson()).toList(),
      'placement': placement,
      'charName': charName,
      'userName': userName,
    },
  );
}

class _RegexWorkshopDialog extends StatefulWidget {
  const _RegexWorkshopDialog({
    required this.characterId,
    required this.characterName,
    required this.userName,
    required this.accentColor,
    required this.initialScopeFilter,
    required this.onLoadScripts,
    required this.onSaveScripts,
    required this.onImportScripts,
    required this.onTestScripts,
  });

  final String characterId;
  final String characterName;
  final String userName;
  final Color accentColor;
  final String initialScopeFilter;
  final RegexWorkshopLoadFn onLoadScripts;
  final RegexWorkshopSaveFn onSaveScripts;
  final RegexWorkshopImportFn onImportScripts;
  final RegexWorkshopTestFn onTestScripts;

  @override
  State<_RegexWorkshopDialog> createState() => _RegexWorkshopDialogState();
}

class _RegexWorkshopDialogState extends State<_RegexWorkshopDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final TextEditingController _sampleCtrl = TextEditingController(
    text: '<note>待隐藏的内部备注</note>「你好，{{user}}，今晚的风很轻。」',
  );

  List<UserRegexScriptModel> _scripts = const <UserRegexScriptModel>[];
  bool _loading = true;
  bool _busy = false;
  String _scopeFilter = 'all'; // all | global | character
  int _testPlacement = 2; // 1 = user, 2 = assistant
  bool _testing = false;
  Map<String, dynamic>? _testResult;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _scopeFilter = const {'all', 'global', 'character'}
            .contains(widget.initialScopeFilter)
        ? widget.initialScopeFilter
        : 'all';
    _tabs = TabController(length: 2, vsync: this);
    _reload();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _sampleCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final list = await widget.onLoadScripts(widget.characterId);
      if (!mounted) return;
      setState(() {
        _scripts = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '加载正则规则失败：$e';
      });
    }
  }

  Future<void> _persist(List<UserRegexScriptModel> next, {String? okTip}) async {
    setState(() => _busy = true);
    try {
      final saved = await widget.onSaveScripts(next);
      if (!mounted) return;
      setState(() {
        _scripts = saved;
        _busy = false;
      });
      if (okTip != null) _toast(okTip);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('保存正则规则失败：$e');
    }
  }

  List<UserRegexScriptModel> get _filteredScripts {
    return _scripts.where((s) {
      if (_scopeFilter == 'global') return s.scope == 'global';
      if (_scopeFilter == 'character') {
        return s.scope == 'character' && s.characterId == widget.characterId;
      }
      return s.scope == 'global' || s.characterId == widget.characterId;
    }).toList();
  }

  List<UserRegexScriptModel> get _activeScriptsForTest {
    return _scripts
        .where(
          (s) =>
              !s.disabled &&
              (s.scope == 'global' || s.characterId == widget.characterId),
        )
        .toList();
  }

  Future<void> _openEditor({UserRegexScriptModel? existing}) async {
    final edited = await showDialog<UserRegexScriptModel>(
      context: context,
      builder: (_) => _RegexRuleEditorDialog(
        existing: existing,
        characterId: widget.characterId,
        characterName: widget.characterName,
        accentColor: widget.accentColor,
      ),
    );
    if (edited == null || !mounted) return;
    final next = List<UserRegexScriptModel>.from(_scripts);
    final idx = next.indexWhere((s) => s.id == edited.id);
    if (idx >= 0) {
      next[idx] = edited;
    } else {
      next.add(edited);
    }
    await _persist(
      next,
      okTip: idx >= 0
          ? '已更新正则「${edited.scriptName}」'
          : '已新增正则「${edited.scriptName}」',
    );
  }

  Future<void> _importFromFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final bytes = picked.files.first.bytes;
      if (bytes == null || bytes.isEmpty) {
        _toast('读取正则 JSON 文件失败');
        return;
      }
      final rawJson = utf8.decode(bytes, allowMalformed: true);
      setState(() => _busy = true);
      final targetScope = _scopeFilter == 'character' ? 'character' : 'global';
      final res = await widget.onImportScripts(
        rawJson: rawJson,
        scope: targetScope,
        characterId: widget.characterId,
      );
      if (!mounted) return;
      setState(() {
        _scripts = res.scripts;
        _busy = false;
      });
      _toast(
        '已导入 ${res.importedCount} 条 SillyTavern 正则'
        '${res.skippedDuplicates > 0 ? '（跳过 ${res.skippedDuplicates} 条重复）' : ''}',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('导入正则 JSON 失败：$e');
    }
  }

  Future<void> _exportJson() async {
    final target = _filteredScripts;
    if (target.isEmpty) {
      _toast('当前视图暂无可导出的正则规则');
      return;
    }
    try {
      final payload = const JsonEncoder.withIndent('  ').convert(
        <String, dynamic>{
          'format': 'moyu_tavern_regex_v1',
          'regex_scripts': target.map((s) => s.toJson()).toList(),
        },
      );
      final saved = await saveBytesAsFile(
        bytes: Uint8List.fromList(utf8.encode(payload)),
        fileName: 'moyu-regex-scripts.json',
        mimeType: 'application/json; charset=utf-8',
        dialogTitle: '导出 SillyTavern 兼容正则脚本',
      );
      if (saved != null) {
        _toast('已导出 ${target.length} 条正则规则：$saved');
      }
    } catch (e) {
      _toast('导出失败：$e');
    }
  }

  Future<void> _runLiveTest() async {
    if (_testing) return;
    setState(() => _testing = true);
    try {
      final res = await widget.onTestScripts(
        sampleText: _sampleCtrl.text,
        scripts: _activeScriptsForTest,
        placement: _testPlacement,
        charName: widget.characterName,
        userName: widget.userName,
      );
      if (!mounted) return;
      setState(() {
        _testResult = res;
        _testing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _testing = false);
      _toast('测试失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final activeCount = _activeScriptsForTest.length;
    final displayOnlyCount =
        _activeScriptsForTest.where((s) => s.layerKey == 'display').length;
    final promptOnlyCount =
        _activeScriptsForTest.where((s) => s.layerKey == 'prompt').length;

    return TavernAdaptiveDialogShell(
      preferredMaxWidth: 880,
      preferredMaxHeight: 720,
      backgroundColor: tokens.surfaceElevated,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 520;
          return Column(
            key: const Key('regex_workshop_dialog'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  narrow ? 14 : 20,
                  12,
                  8,
                  6,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.find_replace_rounded,
                      color: widget.accentColor,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '正则工坊 (Regex Workshop)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: narrow ? 15.5 : 17,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          Text(
                            '已启用 $activeCount 条 | 仅展示 $displayOnlyCount | 仅提示词 $promptOnlyCount（展示层绝不污染 KV-Cache）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              TabBar(
                controller: _tabs,
                labelColor: widget.accentColor,
                indicatorColor: widget.accentColor,
                tabs: const [
                  Tab(text: '规则管理（全局 / 角色）'),
                  Tab(text: '双层实时测试沙盒'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _buildRulesTab(tokens, narrow),
                    _buildTestTab(tokens, narrow),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildRulesTab(TavernThemeTokens tokens, bool narrow) {
    final visible = _filteredScripts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: const Text('当前生效全部', style: TextStyle(fontSize: 12)),
                selected: _scopeFilter == 'all',
                onSelected: (_) => setState(() => _scopeFilter = 'all'),
              ),
              ChoiceChip(
                label: const Text('仅全局规则', style: TextStyle(fontSize: 12)),
                selected: _scopeFilter == 'global',
                onSelected: (_) => setState(() => _scopeFilter = 'global'),
              ),
              ChoiceChip(
                label: Text(
                  '仅 ${widget.characterName}',
                  style: const TextStyle(fontSize: 12),
                ),
                selected: _scopeFilter == 'character',
                onSelected: (_) => setState(() => _scopeFilter = 'character'),
              ),
              const SizedBox(width: 4),
              FilledButton.tonalIcon(
                key: const Key('regex_add_rule_btn'),
                onPressed: _busy ? null : () => _openEditor(),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('新建规则', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('regex_import_json_btn'),
                onPressed: _busy ? null : _importFromFile,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.file_upload_outlined, size: 15),
                label: Text(
                  narrow ? '导入 JSON' : '导入 ST 正则 JSON',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('regex_export_json_btn'),
                onPressed: _busy ? null : _exportJson,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.download_outlined, size: 15),
                label: const Text('导出', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
              : _loadError != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _loadError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: tokens.secondaryText),
                            ),
                            const SizedBox(height: 10),
                            FilledButton.tonal(
                              onPressed: _reload,
                              child: const Text('重试加载'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : visible.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.find_replace_rounded,
                                  size: 36,
                                  color: tokens.secondaryText
                                      .withOpacityCompat(0.55),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '还没有自定义正则规则',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '支持新建展示层/提示词层正则，或直接导入 SillyTavern 正则 JSON 脚本',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12.2,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: visible.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (_, idx) {
                            final rule = visible[idx];
                            final layerTone = switch (rule.layerKey) {
                              'display' => const Color(0xFF10B981),
                              'prompt' => const Color(0xFF38BDF8),
                              _ => const Color(0xFFF59E0B),
                            };
                            final placeText = rule.placement
                                .map((p) => switch (p) {
                                      1 => '旅人输入',
                                      2 => '角色回复',
                                      5 => '世界书',
                                      _ => '#$p',
                                    })
                                .join(' / ');

                            return Container(
                              key: Key('regex_rule_card_${rule.id}'),
                              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                              decoration: BoxDecoration(
                                color: tokens.scaffoldBg.withOpacityCompat(
                                  tokens.isDark ? 0.55 : 0.72,
                                ),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: rule.disabled
                                      ? tokens.glassBorder
                                      : layerTone.withOpacityCompat(0.38),
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Switch.adaptive(
                                    value: !rule.disabled,
                                    onChanged: _busy
                                        ? null
                                        : (enabled) {
                                            final next = _scripts
                                                .map((s) => s.id == rule.id
                                                    ? s.copyWith(
                                                        disabled: !enabled)
                                                    : s)
                                                .toList();
                                            _persist(next);
                                          },
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            Text(
                                              rule.scriptName,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w700,
                                                color: rule.disabled
                                                    ? tokens.secondaryText
                                                    : tokens.primaryText,
                                              ),
                                            ),
                                            _pill(
                                              rule.layerLabel,
                                              layerTone,
                                              tokens,
                                            ),
                                            _pill(
                                              rule.scope == 'character'
                                                  ? '当前角色'
                                                  : '全局',
                                              widget.accentColor,
                                              tokens,
                                            ),
                                            if (rule.source == 'card')
                                              _pill(
                                                '角色卡自带',
                                                const Color(0xFFFB7299),
                                                tokens,
                                              ),
                                            if (rule.isHtmlStatusWidget)
                                              _pill(
                                                'HTML状态栏',
                                                const Color(0xFF06B6D4),
                                                tokens,
                                              ),
                                            _pill(
                                              placeText,
                                              tokens.secondaryText,
                                              tokens,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          '匹配：${rule.findRegex}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.8,
                                            fontFamily: 'monospace',
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                        Text(
                                          '替换：${rule.replaceString.isEmpty ? "（删除匹配内容）" : rule.replaceString}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.8,
                                            fontFamily: 'monospace',
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '编辑规则',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _busy
                                        ? null
                                        : () => _openEditor(existing: rule),
                                    icon: const Icon(Icons.edit_outlined,
                                        size: 18),
                                  ),
                                  IconButton(
                                    tooltip: '删除规则',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _busy
                                        ? null
                                        : () {
                                            final next = _scripts
                                                .where((s) => s.id != rule.id)
                                                .toList();
                                            _persist(
                                              next,
                                              okTip:
                                                  '已删除正则「${rule.scriptName}」',
                                            );
                                          },
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: 18,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .error
                                          .withOpacityCompat(0.85),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
        ),
      ],
    );
  }

  Widget _buildTestTab(TavernThemeTokens tokens, bool narrow) {
    final res = _testResult;
    final valid = res == null || res['validRegex'] != false;
    final errText = (res?['error'] ?? '').toString();
    final displayAfter = (res?['displayAfter'] ?? '').toString();
    final promptAfter = (res?['promptAfter'] ?? '').toString();
    final changedDisplay = res?['changedDisplay'] == true;
    final changedPrompt = res?['changedPrompt'] == true;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '测试目标：',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.primaryText,
                ),
              ),
              ChoiceChip(
                label: const Text('角色回复 (AI)', style: TextStyle(fontSize: 12)),
                selected: _testPlacement == 2,
                onSelected: (_) => setState(() => _testPlacement = 2),
              ),
              ChoiceChip(
                label: const Text('旅人输入 (User)', style: TextStyle(fontSize: 12)),
                selected: _testPlacement == 1,
                onSelected: (_) => setState(() => _testPlacement = 1),
              ),
              FilledButton.icon(
                key: const Key('regex_run_test_btn'),
                onPressed: _testing ? null : _runLiveTest,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.play_arrow_rounded, size: 17),
                label: Text(_testing ? '测试中…' : '运行双层测试'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('regex_test_sample_field'),
            controller: _sampleCtrl,
            minLines: 3,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: '测试样本文本（按当前全部已启用规则模拟执行）',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          if (!valid && errText.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              errText,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12.5,
              ),
            ),
          ],
          if (res != null && valid) ...[
            const SizedBox(height: 14),
            _resultBox(
              key: const Key('regex_test_display_output'),
              title: '展示层输出（用户气泡看到的内容）',
              badge: changedDisplay ? '已替换' : '未命中',
              badgeColor:
                  changedDisplay ? const Color(0xFF10B981) : tokens.secondaryText,
              body: displayAfter,
              tokens: tokens,
            ),
            const SizedBox(height: 10),
            _resultBox(
              key: const Key('regex_test_prompt_output'),
              title: '提示词层输出（发给上游模型的上下文副本）',
              badge: changedPrompt ? '已改写' : '未改动（保护 KV-Cache）',
              badgeColor:
                  changedPrompt ? const Color(0xFF38BDF8) : const Color(0xFF10B981),
              body: promptAfter,
              tokens: tokens,
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultBox({
    required Key key,
    required String title,
    required String badge,
    required Color badgeColor,
    required String body,
    required TavernThemeTokens tokens,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.scaffoldBg.withOpacityCompat(tokens.isDark ? 0.55 : 0.72),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: badgeColor.withOpacityCompat(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              _pill(badge, badgeColor, tokens),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            body.isEmpty ? '（空输出）' : body,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: tokens.primaryText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _pill(String label, Color color, TavernThemeTokens tokens) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacityCompat(tokens.isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.6,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _RegexRuleEditorDialog extends StatefulWidget {
  const _RegexRuleEditorDialog({
    this.existing,
    required this.characterId,
    required this.characterName,
    required this.accentColor,
  });

  final UserRegexScriptModel? existing;
  final String characterId;
  final String characterName;
  final Color accentColor;

  @override
  State<_RegexRuleEditorDialog> createState() => _RegexRuleEditorDialogState();
}

class _RegexRuleEditorDialogState extends State<_RegexRuleEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _findCtrl;
  late final TextEditingController _replaceCtrl;
  late final TextEditingController _minDepthCtrl;
  late final TextEditingController _maxDepthCtrl;

  late String _layer; // display | prompt | both
  late String _scope; // global | character
  late bool _placeUser;
  late bool _placeAi;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.scriptName ?? '');
    _findCtrl = TextEditingController(text: e?.findRegex ?? '');
    _replaceCtrl = TextEditingController(text: e?.replaceString ?? '');
    _minDepthCtrl = TextEditingController(text: e?.minDepth?.toString() ?? '');
    _maxDepthCtrl = TextEditingController(text: e?.maxDepth?.toString() ?? '');
    _layer = e?.layerKey ?? 'display';
    _scope = e?.scope ?? 'global';
    _placeUser = e?.placement.contains(1) ?? false;
    _placeAi = e?.placement.contains(2) ?? true;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _findCtrl.dispose();
    _replaceCtrl.dispose();
    _minDepthCtrl.dispose();
    _maxDepthCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _nameCtrl.text.trim();
    final find = _findCtrl.text.trim();
    if (find.isEmpty) {
      setState(() => _error = '请输入匹配正则表达式（如 /<note>[\\s\\S]*?<\\/note>/gi）');
      return;
    }
    final places = <int>[
      if (_placeUser) 1,
      if (_placeAi) 2,
    ];
    if (places.isEmpty) places.add(2);
    final minD = int.tryParse(_minDepthCtrl.text.trim());
    final maxD = int.tryParse(_maxDepthCtrl.text.trim());
    final result = UserRegexScriptModel(
      id: widget.existing?.id.isNotEmpty == true
          ? widget.existing!.id
          : 'urx_${DateTime.now().microsecondsSinceEpoch}',
      scriptName: name.isEmpty ? '自定义正则' : name,
      findRegex: find,
      replaceString: _replaceCtrl.text,
      trimStrings: widget.existing?.trimStrings ?? const <String>[],
      placement: places,
      disabled: widget.existing?.disabled ?? false,
      markdownOnly: _layer == 'display',
      promptOnly: _layer == 'prompt',
      substituteRegex: widget.existing?.substituteRegex ?? 0,
      minDepth: minD,
      maxDepth: maxD,
      scope: _scope,
      characterId: _scope == 'character' ? widget.characterId : '',
    );
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      key: const Key('regex_rule_editor_dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        widget.existing == null ? '新建正则规则' : '编辑正则规则',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('regex_editor_name_field'),
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '规则名称',
                  hintText: '例如：隐藏内部备注标签 / 去除口癖',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('regex_editor_find_field'),
                controller: _findCtrl,
                decoration: const InputDecoration(
                  labelText: '匹配正则 (findRegex)',
                  hintText: r'/<note>[\s\S]*?<\/note>/gi',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('regex_editor_replace_field'),
                controller: _replaceCtrl,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '替换内容 (replaceString，留空即删除)',
                  hintText: r'支持 $1 / {{match}} 捕获组',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              Text(
                '生效层级（区分展示与提示词，保护 KV-Cache）',
                style: TextStyle(
                  fontSize: 12.3,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('仅展示层（推荐）', style: TextStyle(fontSize: 12)),
                    selected: _layer == 'display',
                    onSelected: (_) => setState(() => _layer = 'display'),
                  ),
                  ChoiceChip(
                    label: const Text('仅提示词层', style: TextStyle(fontSize: 12)),
                    selected: _layer == 'prompt',
                    onSelected: (_) => setState(() => _layer = 'prompt'),
                  ),
                  ChoiceChip(
                    label: const Text('展示 + 提示词双层', style: TextStyle(fontSize: 12)),
                    selected: _layer == 'both',
                    onSelected: (_) => setState(() => _layer = 'both'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('全局生效', style: TextStyle(fontSize: 12)),
                    selected: _scope == 'global',
                    onSelected: (_) => setState(() => _scope = 'global'),
                  ),
                  ChoiceChip(
                    label: Text(
                      '仅限 ${widget.characterName}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: _scope == 'character',
                    onSelected: (_) => setState(() => _scope = 'character'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilterChip(
                    label: const Text('作用于角色回复', style: TextStyle(fontSize: 12)),
                    selected: _placeAi,
                    onSelected: (v) => setState(() => _placeAi = v),
                  ),
                  FilterChip(
                    label: const Text('作用于旅人输入', style: TextStyle(fontSize: 12)),
                    selected: _placeUser,
                    onSelected: (v) => setState(() => _placeUser = v),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _minDepthCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '最小深度 (可选)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _maxDepthCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '最大深度 (可选)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: 12.2,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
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
        FilledButton(
          key: const Key('regex_editor_save_btn'),
          onPressed: _submit,
          child: const Text('保存规则'),
        ),
      ],
    );
  }
}
