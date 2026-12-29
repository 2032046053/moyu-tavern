import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../../core/layout/tavern_adaptive_metrics.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../plugins/presentation/widgets/plugin_sandbox_view.dart';
import 'regex_workshop_sheet.dart';

/// 角色卡内 tavern_helper 脚本快捷按钮（如 `[ 状态栏 ]`）
@immutable
class CardScriptButtonItem {
  const CardScriptButtonItem({
    required this.scriptId,
    required this.scriptName,
    required this.name,
  });

  final String scriptId;
  final String scriptName;
  final String name;

  factory CardScriptButtonItem.fromJson(Map<String, dynamic> j) {
    return CardScriptButtonItem(
      scriptId: (j['scriptId'] ?? '').toString(),
      scriptName: (j['scriptName'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
    );
  }
}

@immutable
class CardScriptSummaryItem {
  const CardScriptSummaryItem({
    required this.id,
    required this.name,
    this.enabled = true,
    this.info = '',
    this.buttons = const <String>[],
  });

  final String id;
  final String name;
  final bool enabled;
  final String info;
  final List<String> buttons;

  factory CardScriptSummaryItem.fromJson(Map<String, dynamic> j) {
    final rawBtns = j['buttons'];
    final btnNames = <String>[];
    if (rawBtns is List) {
      for (final b in rawBtns) {
        if (b is Map && (b['name'] ?? '').toString().trim().isNotEmpty) {
          btnNames.add(b['name'].toString().trim());
        } else if (b is String && b.trim().isNotEmpty) {
          btnNames.add(b.trim());
        }
      }
    }
    return CardScriptSummaryItem(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '角色脚本').toString(),
      enabled: j['enabled'] != false,
      info: (j['info'] ?? '').toString(),
      buttons: btnNames,
    );
  }
}

@immutable
class CardMvuDiffItem {
  const CardMvuDiffItem({
    required this.path,
    required this.label,
    required this.op,
    required this.summary,
    this.before,
    this.after,
  });

  final String path;
  final String label;
  final String op;
  final String summary;
  final dynamic before;
  final dynamic after;

  factory CardMvuDiffItem.fromJson(Map<String, dynamic> j) {
    return CardMvuDiffItem(
      path: (j['path'] ?? '').toString(),
      label: (j['label'] ?? j['path'] ?? '变量').toString(),
      op: (j['op'] ?? 'replace').toString(),
      summary: (j['summary'] ?? '').toString(),
      before: j['before'],
      after: j['after'],
    );
  }
}

/// 单会话的角色卡状态栏与扩展全量数据包（由 GET /api/chats/{chatId}/card-status 返回）
@immutable
class CardStatusBundle {
  const CardStatusBundle({
    required this.chatId,
    required this.characterId,
    required this.characterName,
    this.hasCardHud = false,
    this.enabled = true,
    this.initialized = false,
    this.version = 1,
    this.statData = const <String, dynamic>{},
    this.initData = const <String, dynamic>{},
    this.lastDiff = const <CardMvuDiffItem>[],
    this.lastAnalysis = '',
    this.history = const <Map<String, dynamic>>[],
    this.hasHtmlWidget = false,
    this.latestHtmlTitle = '角色状态栏',
    this.sandboxBaseUrl = '',
    this.worldbookCount = 0,
    this.regexCount = 0,
    this.syncedRegexCount = 0,
    this.htmlStatusRegexCount = 0,
    this.scriptCount = 0,
    this.hasMvu = false,
    this.hasDepthPrompt = false,
    this.depthPromptPreview = '',
    this.scriptButtons = const <CardScriptButtonItem>[],
    this.scripts = const <CardScriptSummaryItem>[],
  });

  final String chatId;
  final String characterId;
  final String characterName;
  final bool hasCardHud;
  final bool enabled;
  final bool initialized;
  final int version;
  final Map<String, dynamic> statData;
  final Map<String, dynamic> initData;
  final List<CardMvuDiffItem> lastDiff;
  final String lastAnalysis;
  final List<Map<String, dynamic>> history;
  final bool hasHtmlWidget;
  final String latestHtmlTitle;
  final String sandboxBaseUrl;
  final int worldbookCount;
  final int regexCount;
  final int syncedRegexCount;
  final int htmlStatusRegexCount;
  final int scriptCount;
  final bool hasMvu;
  final bool hasDepthPrompt;
  final String depthPromptPreview;
  final List<CardScriptButtonItem> scriptButtons;
  final List<CardScriptSummaryItem> scripts;

  bool get hasInteractiveFrontend => hasHtmlWidget || scripts.isNotEmpty;
  bool get hasStructuredStats => statData.isNotEmpty;

  factory CardStatusBundle.fromJson(Map<String, dynamic> j) {
    final bundle = j['bundle'] is Map
        ? Map<String, dynamic>.from(j['bundle'] as Map)
        : const <String, dynamic>{};
    final rawStat = j['statData'];
    final rawInit = j['initData'];
    final rawDiff = j['lastDiff'];
    final rawHist = j['history'];
    final rawBtns = bundle['scriptButtons'];
    final rawScripts = bundle['scripts'];
    final rawDp = bundle['depthPrompt'];

    return CardStatusBundle(
      chatId: (j['chatId'] ?? '').toString(),
      characterId: (j['characterId'] ?? '').toString(),
      characterName: (j['characterName'] ?? '').toString(),
      hasCardHud: j['hasCardHud'] == true,
      enabled: j['enabled'] != false,
      initialized: j['initialized'] == true,
      version: (j['version'] as num?)?.toInt() ?? 1,
      statData: rawStat is Map
          ? Map<String, dynamic>.from(rawStat)
          : const <String, dynamic>{},
      initData: rawInit is Map
          ? Map<String, dynamic>.from(rawInit)
          : const <String, dynamic>{},
      lastDiff: rawDiff is List
          ? rawDiff
              .whereType<Map>()
              .map(
                (e) => CardMvuDiffItem.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : const <CardMvuDiffItem>[],
      lastAnalysis: (j['lastAnalysis'] ?? '').toString(),
      history: rawHist is List
          ? rawHist
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : const <Map<String, dynamic>>[],
      hasHtmlWidget: j['hasHtmlWidget'] == true,
      latestHtmlTitle: (j['latestHtmlTitle'] ?? '角色状态栏').toString(),
      sandboxBaseUrl: (j['sandboxBaseUrl'] ?? '').toString(),
      worldbookCount: (bundle['worldbookCount'] as num?)?.toInt() ?? 0,
      regexCount: (bundle['regexCount'] as num?)?.toInt() ?? 0,
      syncedRegexCount: (bundle['syncedRegexCount'] as num?)?.toInt() ?? 0,
      htmlStatusRegexCount:
          (bundle['htmlStatusRegexCount'] as num?)?.toInt() ?? 0,
      scriptCount: (bundle['scriptCount'] as num?)?.toInt() ?? 0,
      hasMvu: bundle['hasMvu'] == true,
      hasDepthPrompt: bundle['hasDepthPrompt'] == true,
      depthPromptPreview: rawDp is Map ? (rawDp['prompt'] ?? '').toString() : '',
      scriptButtons: rawBtns is List
          ? rawBtns
              .whereType<Map>()
              .map(
                (e) =>
                    CardScriptButtonItem.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : const <CardScriptButtonItem>[],
      scripts: rawScripts is List
          ? rawScripts
              .whereType<Map>()
              .map(
                (e) =>
                    CardScriptSummaryItem.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : const <CardScriptSummaryItem>[],
    );
  }
}

/// 拉取当前会话角色卡状态栏与扩展摘要
Future<CardStatusBundle?> fetchChatCardStatus(String chatId) async {
  if (chatId.trim().isEmpty || !TavernApiClient.instance.hasToken) {
    return null;
  }
  try {
    final res = await TavernApiClient.instance.getJson(
      '/api/chats/${Uri.encodeComponent(chatId)}/card-status',
    );
    return CardStatusBundle.fromJson(res);
  } catch (_) {
    return null;
  }
}

/// 聊天框上方的轻量「主角状态 / 状态栏」快捷胶囊条（仅当角色卡自带 MVU / 脚本 / HTML 状态栏时展示）
class CardStatusQuickBar extends StatelessWidget {
  const CardStatusQuickBar({
    super.key,
    required this.bundle,
    required this.accentColor,
    required this.collapsed,
    required this.onToggleCollapsed,
    required this.onOpenStatusPanel,
    required this.onOpenScriptButton,
  });

  final CardStatusBundle bundle;
  final Color accentColor;
  final bool collapsed;
  final VoidCallback onToggleCollapsed;
  final VoidCallback onOpenStatusPanel;
  final void Function(CardScriptButtonItem button) onOpenScriptButton;

  @override
  Widget build(BuildContext context) {
    if (!bundle.hasCardHud) return const SizedBox.shrink();
    final tokens = context.tavernTokens;

    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Align(
          alignment: Alignment.centerRight,
          child: InkWell(
            key: const Key('card_status_reopen_chip'),
            borderRadius: BorderRadius.circular(999),
            onTap: onToggleCollapsed,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withOpacityCompat(
                  tokens.isDark ? 0.86 : 0.94,
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: accentColor.withOpacityCompat(0.38),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: bundle.enabled
                          ? const Color(0xFF10B981)
                          : tokens.secondaryText,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '状态栏',
                    style: TextStyle(
                      fontSize: 11.2,
                      fontWeight: FontWeight.w600,
                      color: tokens.primaryText,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final diffCount = bundle.lastDiff.length;
    final primaryLabel = bundle.hasStructuredStats || bundle.hasMvu
        ? '主角状态'
        : '状态栏';
    final extraButtons = bundle.scriptButtons
        .where((b) => b.name.trim().isNotEmpty)
        .take(4)
        .toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          height: 32,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _QuickHudPill(
                        key: const Key('card_status_primary_pill'),
                        accentColor: accentColor,
                        leadingDotColor: bundle.enabled
                            ? const Color(0xFF10B981)
                            : tokens.secondaryText,
                        label: primaryLabel,
                        badge: diffCount > 0
                            ? '+$diffCount'
                            : (bundle.hasHtmlWidget ? '前端' : null),
                        highlighted: true,
                        onTap: onOpenStatusPanel,
                      ),
                      for (final btn in extraButtons) ...[
                        const SizedBox(width: 6),
                        _QuickHudPill(
                          key: Key('card_script_btn_${btn.scriptId}_${btn.name}'),
                          accentColor: accentColor,
                          icon: Icons.widgets_outlined,
                          label: btn.name,
                          onTap: () => onOpenScriptButton(btn),
                        ),
                      ],
                      if (bundle.regexCount > 0) ...[
                        const SizedBox(width: 6),
                        _QuickHudPill(
                          accentColor: const Color(0xFF06B6D4),
                          icon: Icons.auto_fix_high_rounded,
                          label: '卡内正则 ${bundle.regexCount}',
                          onTap: onOpenStatusPanel,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: '收起状态栏快捷条',
                child: InkWell(
                  key: const Key('card_status_collapse_btn'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: onToggleCollapsed,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withOpacityCompat(
                        tokens.isDark ? 0.62 : 0.88,
                      ),
                      shape: BoxShape.circle,
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      size: 13.5,
                      color: tokens.secondaryText,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickHudPill extends StatelessWidget {
  const _QuickHudPill({
    super.key,
    required this.accentColor,
    required this.label,
    required this.onTap,
    this.leadingDotColor,
    this.icon,
    this.badge,
    this.highlighted = false,
  });

  final Color accentColor;
  final String label;
  final VoidCallback onTap;
  final Color? leadingDotColor;
  final IconData? icon;
  final String? badge;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: highlighted
                ? accentColor.withOpacityCompat(tokens.isDark ? 0.22 : 0.14)
                : tokens.surfaceElevated.withOpacityCompat(
                    tokens.isDark ? 0.80 : 0.92,
                  ),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlighted
                  ? accentColor.withOpacityCompat(0.50)
                  : tokens.glassBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leadingDotColor != null) ...[
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: leadingDotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ] else if (icon != null) ...[
                Icon(icon, size: 13.5, color: accentColor),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: highlighted ? FontWeight.w700 : FontWeight.w600,
                  color: tokens.primaryText,
                ),
              ),
              if (badge != null && badge!.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
                  decoration: BoxDecoration(
                    color: accentColor.withOpacityCompat(0.24),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badge!,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: tokens.isDark ? Colors.white : accentColor,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

typedef CardStatusSaveFn = Future<CardStatusBundle> Function({
  bool? enabled,
  Map<String, dynamic>? statData,
  bool resetToInit,
});
typedef CardRegexSyncFn = Future<int> Function();

/// 打开角色卡「主角状态栏与自带扩展」综合浮窗（原生高颜值状态面板 + 原版前端沙盒 + 扩展总览）
Future<void> showCardStatusHudDialog({
  required BuildContext context,
  required CardStatusBundle initialBundle,
  required Color accentColor,
  required String userName,
  int? initialTabIndex,
  String? initialScriptId,
  String? initialButtonName,
  ValueChanged<CardStatusBundle>? onBundleUpdated,
  ValueChanged<String>? onSlashCommand,
  CardStatusSaveFn? onSaveStatus,
  CardRegexSyncFn? onSyncCardRegex,
  VoidCallback? onOpenRegexWorkshop,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _CardStatusHudDialog(
      initialBundle: initialBundle,
      accentColor: accentColor,
      userName: userName,
      initialTabIndex: initialTabIndex,
      initialScriptId: initialScriptId,
      initialButtonName: initialButtonName,
      onBundleUpdated: onBundleUpdated,
      onSlashCommand: onSlashCommand,
      onSaveStatus: onSaveStatus,
      onSyncCardRegex: onSyncCardRegex,
      onOpenRegexWorkshop: onOpenRegexWorkshop,
    ),
  );
}

class _CardStatusHudDialog extends StatefulWidget {
  const _CardStatusHudDialog({
    required this.initialBundle,
    required this.accentColor,
    required this.userName,
    this.initialTabIndex,
    this.initialScriptId,
    this.initialButtonName,
    this.onBundleUpdated,
    this.onSlashCommand,
    this.onSaveStatus,
    this.onSyncCardRegex,
    this.onOpenRegexWorkshop,
  });

  final CardStatusBundle initialBundle;
  final Color accentColor;
  final String userName;
  final int? initialTabIndex;
  final String? initialScriptId;
  final String? initialButtonName;
  final ValueChanged<CardStatusBundle>? onBundleUpdated;
  final ValueChanged<String>? onSlashCommand;
  final CardStatusSaveFn? onSaveStatus;
  final CardRegexSyncFn? onSyncCardRegex;
  final VoidCallback? onOpenRegexWorkshop;

  @override
  State<_CardStatusHudDialog> createState() => _CardStatusHudDialogState();
}

class _CardStatusHudDialogState extends State<_CardStatusHudDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late CardStatusBundle _bundle;
  bool _busy = false;
  String _sandboxMode = 'widget'; // widget | script
  String _selectedScriptId = '';
  String _selectedButton = '';
  int _sandboxReloadTick = 0;

  @override
  void initState() {
    super.initState();
    _bundle = widget.initialBundle;
    if ((widget.initialScriptId ?? '').isNotEmpty) {
      _sandboxMode = 'script';
      _selectedScriptId = widget.initialScriptId!;
      _selectedButton = widget.initialButtonName ?? '';
    } else if (_bundle.hasHtmlWidget) {
      _sandboxMode = 'widget';
    } else if (_bundle.scripts.isNotEmpty) {
      _sandboxMode = 'script';
      _selectedScriptId = _bundle.scripts.first.id;
    }

    final defaultTab = widget.initialTabIndex ??
        (_bundle.hasStructuredStats
            ? 0
            : (_bundle.hasInteractiveFrontend ? 1 : 2));
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex: defaultTab.clamp(0, 2),
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }

  Future<CardStatusBundle> _defaultSaveStatus({
    bool? enabled,
    Map<String, dynamic>? statData,
    bool resetToInit = false,
  }) async {
    final res = await TavernApiClient.instance.putJson(
      '/api/chats/${Uri.encodeComponent(_bundle.chatId)}/card-status',
      <String, dynamic>{
        if (enabled != null) 'enabled': enabled,
        if (statData != null) 'statData': statData,
        'resetToInit': resetToInit,
      },
    );
    return CardStatusBundle.fromJson(res);
  }

  Future<void> _updateStatus({
    bool? enabled,
    Map<String, dynamic>? statData,
    bool resetToInit = false,
    String? toastMessage,
  }) async {
    setState(() => _busy = true);
    try {
      final saver = widget.onSaveStatus ?? _defaultSaveStatus;
      final updated = await saver(
        enabled: enabled,
        statData: statData,
        resetToInit: resetToInit,
      );
      if (!mounted) return;
      setState(() {
        _bundle = updated;
        _busy = false;
      });
      widget.onBundleUpdated?.call(updated);
      if (toastMessage != null) _toast(toastMessage);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('更新状态失败：$e');
    }
  }

  Future<void> _refreshFromServer() async {
    final latest = await fetchChatCardStatus(_bundle.chatId);
    if (!mounted || latest == null) return;
    setState(() => _bundle = latest);
    widget.onBundleUpdated?.call(latest);
  }

  Future<void> _syncCardRegexes() async {
    setState(() => _busy = true);
    try {
      int added = 0;
      if (widget.onSyncCardRegex != null) {
        added = await widget.onSyncCardRegex!();
      } else {
        final res = await TavernApiClient.instance.postJson(
          '/api/characters/${Uri.encodeComponent(_bundle.characterId)}/sync-card-regex',
          const <String, dynamic>{},
        );
        added = (res['addedCount'] as num?)?.toInt() ?? 0;
      }
      await _refreshFromServer();
      if (!mounted) return;
      setState(() => _busy = false);
      _toast(
        added > 0
            ? '已同步 $added 条角色卡内置正则至正则工坊'
            : '该角色卡内置正则均已在正则工坊中纳管',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('同步卡内正则失败：$e');
    }
  }

  Future<void> _openJsonEditor() async {
    final ctrl = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(_bundle.statData),
    );
    String? err;
    final edited = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('手动编辑角色状态变量 (stat_data)'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: ctrl,
                  maxLines: 14,
                  style: const TextStyle(fontSize: 12.2, fontFamily: 'monospace'),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: '{"心里话": "...", "场景读数": {"地点": "..."}}',
                  ),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    err!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFEF4444),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                try {
                  final decoded = jsonDecode(ctrl.text);
                  if (decoded is! Map) {
                    setDlg(() => err = '根节点必须是 JSON 对象（{ ... }）');
                    return;
                  }
                  Navigator.of(ctx).pop(Map<String, dynamic>.from(decoded));
                } catch (e) {
                  setDlg(() => err = 'JSON 格式错误：$e');
                }
              },
              child: const Text('保存变量'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (edited != null) {
      await _updateStatus(
        statData: edited,
        toastMessage: '已保存状态栏变量并同步至下一轮剧情',
      );
    }
  }

  String _resolvedSandboxUrl(bool isDark) {
    final base = _bundle.sandboxBaseUrl.trim();
    if (base.isEmpty) return '';
    final full = base.startsWith('http://') || base.startsWith('https://')
        ? base
        : '${TavernApiClient.instance.baseUrl}$base';
    final sep = full.contains('?') ? '&' : '?';
    final params = <String>[
      'mode=${Uri.encodeQueryComponent(_sandboxMode)}',
      'theme=${isDark ? 'dark' : 'light'}',
      if (_selectedScriptId.isNotEmpty)
        'scriptId=${Uri.encodeQueryComponent(_selectedScriptId)}',
      if (_selectedButton.isNotEmpty)
        'button=${Uri.encodeQueryComponent(_selectedButton)}',
      '_r=$_sandboxReloadTick',
    ].join('&');
    return '$full$sep$params';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final mq = MediaQuery.sizeOf(context);
    final metrics = TavernAdaptiveMetrics.of(context);
    final narrow = mq.width < 680;
    final dialogW = narrow ? mq.width * 0.96 : (mq.width * 0.78).clamp(660.0, 880.0);
    final dialogH = (mq.height * (narrow ? 0.90 : 0.86)).clamp(460.0, 780.0);

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: narrow ? 8 : 24,
        vertical: narrow ? 12 : 20,
      ),
      child: Container(
        key: const Key('card_status_hud_dialog'),
        width: dialogW,
        height: dialogH,
        decoration: BoxDecoration(
          color: tokens.surfaceElevated.withOpacityCompat(
            tokens.isDark ? 0.97 : 0.98,
          ),
          borderRadius: BorderRadius.circular(metrics.isTouchPrimary ? 20 : 18),
          border: Border.all(
            color: widget.accentColor.withOpacityCompat(0.32),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacityCompat(tokens.isDark ? 0.45 : 0.16),
              blurRadius: 30,
              offset: const Offset(0, 14),
            ),
          ],
        ),
        child: Column(
          children: [
            // 顶部标题条
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          widget.accentColor.withOpacityCompat(0.28),
                          const Color(0xFF38BDF8).withOpacityCompat(0.22),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      Icons.dashboard_customize_rounded,
                      size: 19,
                      color: widget.accentColor,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_bundle.characterName} 状态栏与扩展',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          '版本 v${_bundle.version} | 世界书 ${_bundle.worldbookCount} | 正则 ${_bundle.regexCount} | 脚本 ${_bundle.scriptCount}',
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
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                  ),
                ],
              ),
            ),
            TabBar(
              controller: _tabs,
              labelColor: widget.accentColor,
              unselectedLabelColor: tokens.secondaryText,
              indicatorColor: widget.accentColor,
              labelStyle:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              tabs: [
                Tab(
                  text: _bundle.hasStructuredStats
                      ? '状态面板 (${_bundle.statData.length})'
                      : '状态面板',
                ),
                Tab(
                  text: _bundle.hasInteractiveFrontend ? '原版前端 ●' : '原版前端',
                ),
                const Tab(text: '卡内扩展'),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildNativeStatusTab(tokens, narrow),
                  _buildFrontendSandboxTab(tokens),
                  _buildCardBundleTab(tokens),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNativeStatusTab(TavernThemeTokens tokens, bool narrow) {
    final statData = _bundle.statData;
    final diffKeys = <String>{
      for (final d in _bundle.lastDiff) ...[d.path, d.label],
    };

    // 将 statData 智能拆分为：顶部指标/进度卡、心里话独白卡、分组区块卡（对齐酒馆精美状态栏视觉层次）
    final kpiEntries = <MapEntry<String, dynamic>>[];
    final quoteEntries = <MapEntry<String, dynamic>>[];
    final sectionEntries = <MapEntry<String, dynamic>>[];

    for (final entry in statData.entries) {
      final key = entry.key.trim();
      if (key.startsWith('\$') || key.startsWith('__')) continue;
      final unwrapped = _unwrapMvuValue(entry.value);
      if (unwrapped is Map) {
        sectionEntries.add(entry);
      } else if (_isQuoteFieldName(key) ||
          (unwrapped is String && unwrapped.length > 26)) {
        quoteEntries.add(entry);
      } else if (unwrapped is List && !_isMvuTuple(entry.value)) {
        sectionEntries.add(entry);
      } else {
        kpiEntries.add(entry);
      }
    }

    return Column(
      children: [
        // 顶部柔和控制条
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch.adaptive(
                    value: _bundle.enabled,
                    onChanged: _busy
                        ? null
                        : (v) => _updateStatus(
                              enabled: v,
                              toastMessage:
                                  v ? '已启用角色卡 MVU 状态追踪' : '已暂停角色卡 MVU 状态追踪',
                            ),
                  ),
                  Text(
                    _bundle.enabled ? '自动追踪中' : '已暂停追踪',
                    style: TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w600,
                      color: tokens.primaryText,
                    ),
                  ),
                ],
              ),
              OutlinedButton.icon(
                key: const Key('card_status_edit_json_btn'),
                onPressed: _busy ? null : _openJsonEditor,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.data_object_rounded, size: 15),
                label: const Text('编辑 JSON', style: TextStyle(fontSize: 12)),
              ),
              if (_bundle.initData.isNotEmpty)
                OutlinedButton.icon(
                  key: const Key('card_status_reset_init_btn'),
                  onPressed: _busy
                      ? null
                      : () => _updateStatus(
                            resetToInit: true,
                            toastMessage: '已重置为角色卡 [InitVar] 初始状态',
                          ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.restart_alt_rounded, size: 15),
                  label: const Text('重置初始值', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: statData.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.auto_awesome_mosaic_outlined,
                          size: 38,
                          color: tokens.secondaryText.withOpacityCompat(0.55),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '当前尚未采集到结构化 MVU 状态变量',
                          style: TextStyle(
                            fontSize: 14.2,
                            fontWeight: FontWeight.w600,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _bundle.hasInteractiveFrontend
                              ? '该角色卡使用自定义 HTML/脚本渲染状态栏，可切换到「原版前端」标签直接打开！'
                              : '当角色卡包含 [InitVar] 世界书词条，或 AI 输出 <UpdateVariable> / <状态栏> 时会自动呈现在此。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.secondaryText,
                          ),
                        ),
                        if (_bundle.hasInteractiveFrontend) ...[
                          const SizedBox(height: 12),
                          FilledButton.tonalIcon(
                            onPressed: () => _tabs.animateTo(1),
                            icon: const Icon(Icons.web_asset_rounded, size: 16),
                            label: const Text('切换到原版前端面板'),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              : Container(
                  decoration: BoxDecoration(
                    gradient: tokens.isDark
                        ? LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              widget.accentColor.withOpacityCompat(0.08),
                              const Color(0xFF38BDF8).withOpacityCompat(0.05),
                            ],
                          )
                        : const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color(0xFFFDF2F8),
                              Color(0xFFEFF6FF),
                            ],
                          ),
                  ),
                  child: ListView(
                    padding: const EdgeInsets.all(14),
                    children: [
                      if (_bundle.lastDiff.isNotEmpty) ...[
                        _buildRecentDiffStrip(tokens),
                        const SizedBox(height: 12),
                      ],
                      if (kpiEntries.isNotEmpty) ...[
                        _buildKpiGrid(tokens, kpiEntries, diffKeys, narrow),
                        const SizedBox(height: 12),
                      ],
                      for (final q in quoteEntries) ...[
                        _buildQuoteCard(tokens, q.key, q.value, diffKeys),
                        const SizedBox(height: 12),
                      ],
                      for (final sec in sectionEntries) ...[
                        _buildSectionCard(tokens, sec.key, sec.value, diffKeys),
                        const SizedBox(height: 12),
                      ],
                      if (_bundle.lastAnalysis.trim().isNotEmpty) ...[
                        _buildAnalysisBox(tokens, _bundle.lastAnalysis),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildRecentDiffStrip(TavernThemeTokens tokens) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFF10B981).withOpacityCompat(
          tokens.isDark ? 0.14 : 0.10,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFF10B981).withOpacityCompat(0.32),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.trending_up_rounded,
                size: 15,
                color: Color(0xFF10B981),
              ),
              const SizedBox(width: 6),
              Text(
                '本轮状态更新（${_bundle.lastDiff.length} 项）',
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: _bundle.lastDiff.take(8).map((d) {
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated.withOpacityCompat(
                    tokens.isDark ? 0.65 : 0.90,
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  d.summary.isNotEmpty ? d.summary : d.label,
                  style: TextStyle(
                    fontSize: 11.4,
                    color: tokens.primaryText,
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiGrid(
    TavernThemeTokens tokens,
    List<MapEntry<String, dynamic>> entries,
    Set<String> diffKeys,
    bool narrow,
  ) {
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 420 ? 2 : 1;
        final itemW = cols == 2 ? (box.maxWidth - 10) / 2 : box.maxWidth;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: entries.map((e) {
            final val = _unwrapMvuValue(e.value);
            final desc = _mvuTupleDescription(e.value);
            final changed = diffKeys.contains(e.key);
            final numVal = _extractGaugeRatio(val);
            return SizedBox(
              width: itemW,
              child: Container(
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: tokens.isDark
                      ? tokens.scaffoldBg.withOpacityCompat(0.68)
                      : Colors.white.withOpacityCompat(0.92),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: changed
                        ? const Color(0xFF10B981).withOpacityCompat(0.55)
                        : widget.accentColor.withOpacityCompat(0.18),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            e.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.8,
                              fontWeight: FontWeight.w600,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                        if (changed)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  const Color(0xFF10B981).withOpacityCompat(0.18),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '更新',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF10B981),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _formatScalarValue(val),
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                    if (numVal != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: numVal,
                          minHeight: 6,
                          backgroundColor: tokens.glassBorder,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            widget.accentColor,
                          ),
                        ),
                      ),
                    ],
                    if (desc.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        desc,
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
            );
          }).toList(),
        );
      },
    );
  }

  Widget _buildQuoteCard(
    TavernThemeTokens tokens,
    String title,
    dynamic rawValue,
    Set<String> diffKeys,
  ) {
    final text = _formatScalarValue(_unwrapMvuValue(rawValue));
    final changed = diffKeys.contains(title);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.isDark
            ? tokens.scaffoldBg.withOpacityCompat(0.70)
            : Colors.white.withOpacityCompat(0.94),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: changed
              ? const Color(0xFF10B981).withOpacityCompat(0.55)
              : widget.accentColor.withOpacityCompat(0.20),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: widget.accentColor.withOpacityCompat(0.16),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.chat_bubble_rounded,
              size: 15,
              color: widget.accentColor,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 13.4,
                    height: 1.5,
                    color: tokens.primaryText.withOpacityCompat(0.92),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard(
    TavernThemeTokens tokens,
    String sectionTitle,
    dynamic rawValue,
    Set<String> diffKeys,
  ) {
    final unwrapped = _unwrapMvuValue(rawValue);
    final sectionIcon = _pickSectionIcon(sectionTitle);
    String rightBadge = '';
    if (unwrapped is Map) {
      rightBadge = '${unwrapped.length} 项';
    } else if (unwrapped is List) {
      rightBadge = '${unwrapped.length} 项';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.isDark
            ? tokens.scaffoldBg.withOpacityCompat(0.68)
            : Colors.white.withOpacityCompat(0.94),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: widget.accentColor.withOpacityCompat(0.18),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: widget.accentColor.withOpacityCompat(0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(sectionIcon, size: 15, color: widget.accentColor),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  sectionTitle,
                  style: TextStyle(
                    fontSize: 13.8,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              if (rightBadge.isNotEmpty)
                Text(
                  rightBadge,
                  style: TextStyle(
                    fontSize: 11.8,
                    color: tokens.secondaryText,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.isDark
                  ? Colors.white.withOpacityCompat(0.03)
                  : const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(14),
            ),
            child: unwrapped is Map
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final sub in unwrapped.entries)
                        if (!sub.key.toString().startsWith('\$'))
                          _buildSectionFieldRow(
                            tokens,
                            sectionTitle,
                            sub.key.toString(),
                            sub.value,
                            diffKeys,
                          ),
                    ],
                  )
                : unwrapped is List
                    ? Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: unwrapped.map((item) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: widget.accentColor.withOpacityCompat(0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _formatScalarValue(_unwrapMvuValue(item)),
                              style: TextStyle(
                                fontSize: 12.2,
                                color: tokens.primaryText,
                              ),
                            ),
                          );
                        }).toList(),
                      )
                    : Text(
                        _formatScalarValue(unwrapped),
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.primaryText,
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionFieldRow(
    TavernThemeTokens tokens,
    String parentKey,
    String fieldKey,
    dynamic rawValue,
    Set<String> diffKeys,
  ) {
    final val = _unwrapMvuValue(rawValue);
    final changed = diffKeys.contains(fieldKey) ||
        diffKeys.contains('$parentKey/$fieldKey') ||
        diffKeys.contains('$parentKey.$fieldKey');

    if (val is Map) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              fieldKey,
              style: TextStyle(
                fontSize: 11.8,
                fontWeight: FontWeight.w700,
                color: widget.accentColor,
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final nested in val.entries)
                    if (!nested.key.toString().startsWith('\$'))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '${nested.key}：${_formatScalarValue(_unwrapMvuValue(nested.value))}',
                          style: TextStyle(
                            fontSize: 12.6,
                            height: 1.45,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final ratio = _extractGaugeRatio(val);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                fieldKey,
                style: TextStyle(
                  fontSize: 11.5,
                  color: tokens.secondaryText,
                ),
              ),
              if (changed) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withOpacityCompat(0.18),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '更新',
                    style: TextStyle(
                      fontSize: 9.8,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF10B981),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(
            val is List
                ? val.map((e) => _formatScalarValue(_unwrapMvuValue(e))).join('、')
                : _formatScalarValue(val),
            style: TextStyle(
              fontSize: 13.8,
              fontWeight: FontWeight.w600,
              height: 1.45,
              color: tokens.primaryText,
            ),
          ),
          if (ratio != null) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 5,
                backgroundColor: tokens.glassBorder,
                valueColor: AlwaysStoppedAnimation<Color>(widget.accentColor),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAnalysisBox(TavernThemeTokens tokens, String analysis) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated.withOpacityCompat(0.75),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '变量推演记录 (<Analysis>)',
            style: TextStyle(
              fontSize: 11.8,
              fontWeight: FontWeight.w700,
              color: tokens.secondaryText,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            analysis,
            style: TextStyle(
              fontSize: 12.2,
              height: 1.5,
              color: tokens.primaryText.withOpacityCompat(0.88),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFrontendSandboxTab(TavernThemeTokens tokens) {
    final url = _resolvedSandboxUrl(tokens.isDark);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_bundle.hasHtmlWidget)
                ChoiceChip(
                  label: Text(
                    '正则状态栏：${_bundle.latestHtmlTitle}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected: _sandboxMode == 'widget',
                  onSelected: (_) => setState(() {
                    _sandboxMode = 'widget';
                    _selectedButton = '';
                  }),
                ),
              for (final sc in _bundle.scripts)
                ChoiceChip(
                  label: Text(
                    '脚本：${sc.name}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected:
                      _sandboxMode == 'script' && _selectedScriptId == sc.id,
                  onSelected: (_) => setState(() {
                    _sandboxMode = 'script';
                    _selectedScriptId = sc.id;
                    _selectedButton = sc.buttons.isNotEmpty ? sc.buttons.first : '';
                  }),
                ),
              IconButton(
                tooltip: '刷新前端沙盒',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _sandboxReloadTick++),
                icon: Icon(
                  Icons.refresh_rounded,
                  size: 18,
                  color: tokens.secondaryText,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: url.isEmpty
              ? Center(
                  child: Text(
                    '暂未检测到可渲染的角色卡前端面板或脚本',
                    style: TextStyle(color: tokens.secondaryText),
                  ),
                )
              : ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    bottom: Radius.circular(18),
                  ),
                  child: PluginSandboxView(
                    sandboxUrl: url,
                    isVisible: true,
                    chatRevision: _bundle.version,
                    onStateSynced: () => unawaited(_refreshFromServer()),
                    onSlashCommand: widget.onSlashCommand,
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildCardBundleTab(TavernThemeTokens tokens) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _bundleInfoTile(
          tokens,
          icon: Icons.auto_stories_rounded,
          tint: const Color(0xFF8B5CF6),
          title: '配套世界书词条',
          subtitle: _bundle.worldbookCount > 0
              ? '已自动提取并绑定 ${_bundle.worldbookCount} 条设定词条'
              : '该角色卡未附带内嵌世界书',
        ),
        const SizedBox(height: 10),
        _bundleInfoTile(
          tokens,
          icon: Icons.find_replace_rounded,
          tint: const Color(0xFF06B6D4),
          title: '角色卡内置正则（${_bundle.regexCount} 条）',
          subtitle: _bundle.regexCount > 0
              ? '已纳管进正则工坊 ${_bundle.syncedRegexCount} 条 | 其中 HTML 前端状态栏模板 ${_bundle.htmlStatusRegexCount} 条'
              : '该角色卡未附带 extensions.regex_scripts 正则脚本',
          trailing: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (_bundle.regexCount > 0 &&
                  _bundle.syncedRegexCount < _bundle.regexCount)
                OutlinedButton(
                  key: const Key('card_sync_regex_btn'),
                  onPressed: _busy ? null : _syncCardRegexes,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('同步到工坊', style: TextStyle(fontSize: 12)),
                ),
              FilledButton.tonal(
                key: const Key('card_open_regex_workshop_btn'),
                onPressed: () {
                  if (widget.onOpenRegexWorkshop != null) {
                    Navigator.of(context).pop();
                    widget.onOpenRegexWorkshop!();
                    return;
                  }
                  Navigator.of(context).pop();
                  showRegexWorkshopDialog(
                    context: context,
                    characterId: _bundle.characterId,
                    characterName: _bundle.characterName,
                    userName: widget.userName,
                    accentColor: widget.accentColor,
                    initialScopeFilter: 'character',
                  );
                },
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('在正则工坊管理', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _bundleInfoTile(
          tokens,
          icon: Icons.extension_rounded,
          tint: const Color(0xFFFB7299),
          title: '卡内酒馆助手脚本（${_bundle.scriptCount} 个）',
          subtitle: _bundle.scripts.isEmpty
              ? '该角色卡未附带 tavern_helper 前端脚本'
              : _bundle.scripts
                  .map((s) => s.buttons.isEmpty
                      ? s.name
                      : '${s.name}（按钮：${s.buttons.join(' / ')}）')
                  .join('\n'),
          trailing: _bundle.scripts.isNotEmpty
              ? FilledButton.tonal(
                  onPressed: () {
                    setState(() {
                      _sandboxMode = 'script';
                      _selectedScriptId = _bundle.scripts.first.id;
                    });
                    _tabs.animateTo(1);
                  },
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('在沙盒运行', style: TextStyle(fontSize: 12)),
                )
              : null,
        ),
        if (_bundle.hasDepthPrompt) ...[
          const SizedBox(height: 10),
          _bundleInfoTile(
            tokens,
            icon: Icons.layers_rounded,
            tint: const Color(0xFFF59E0B),
            title: '角色卡深度提示词 (depth_prompt)',
            subtitle: _bundle.depthPromptPreview.length > 180
                ? '${_bundle.depthPromptPreview.substring(0, 180)}…'
                : _bundle.depthPromptPreview,
          ),
        ],
        if (_bundle.history.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            '最近变量变更记录',
            style: TextStyle(
              fontSize: 12.6,
              fontWeight: FontWeight.w700,
              color: tokens.secondaryText,
            ),
          ),
          const SizedBox(height: 8),
          for (final h in _bundle.history.reversed.take(10))
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.scaffoldBg.withOpacityCompat(0.55),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: tokens.glassBorder),
              ),
              child: Row(
                children: [
                  Text(
                    'v${h['version'] ?? ''}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: widget.accentColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      (h['summary'] ?? '状态更新').toString(),
                      style: TextStyle(
                        fontSize: 12.2,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _bundleInfoTile(
    TavernThemeTokens tokens, {
    required IconData icon,
    required Color tint,
    required String title,
    required String subtitle,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: tokens.scaffoldBg.withOpacityCompat(tokens.isDark ? 0.56 : 0.78),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: tint.withOpacityCompat(0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: tint.withOpacityCompat(0.16),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 16, color: tint),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.6,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12.3,
              height: 1.48,
              color: tokens.secondaryText,
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(height: 10),
            trailing,
          ],
        ],
      ),
    );
  }
}

bool _isMvuTuple(dynamic v) {
  return v is List &&
      v.length == 2 &&
      v[1] is String &&
      v[0] is! Map &&
      v[0] is! List;
}

dynamic _unwrapMvuValue(dynamic v) {
  if (_isMvuTuple(v)) return (v as List)[0];
  return v;
}

String _mvuTupleDescription(dynamic v) {
  if (_isMvuTuple(v)) return ((v as List)[1] ?? '').toString().trim();
  return '';
}

bool _isQuoteFieldName(String key) {
  final low = key.toLowerCase();
  return low.contains('心里话') ||
      low.contains('内心') ||
      low.contains('心声') ||
      low.contains('独白') ||
      low.contains('想法') ||
      low.contains('thought') ||
      low.contains('monologue');
}

String _formatScalarValue(dynamic v) {
  if (v == null) return '—';
  if (v is bool) return v ? '是' : '否';
  if (v is num) {
    if (v is double && v == v.roundToDouble()) return v.toInt().toString();
    return v.toString();
  }
  if (v is String) return v.trim().isEmpty ? '—' : v.trim();
  try {
    return jsonEncode(v);
  } catch (_) {
    return v.toString();
  }
}

double? _extractGaugeRatio(dynamic v) {
  if (v is num) {
    if (v >= 0 && v <= 100) return (v / 100.0).clamp(0.0, 1.0);
    return null;
  }
  if (v is String) {
    final ratioM = RegExp(r'^(\d+(?:\.\d+)?)\s*/\s*(\d+(?:\.\d+)?)$').firstMatch(v.trim());
    if (ratioM != null) {
      final a = double.tryParse(ratioM.group(1)!);
      final b = double.tryParse(ratioM.group(2)!);
      if (a != null && b != null && b > 0) {
        return (a / b).clamp(0.0, 1.0);
      }
    }
    final pctM = RegExp(r'^(\d+(?:\.\d+)?)%$').firstMatch(v.trim());
    if (pctM != null) {
      final p = double.tryParse(pctM.group(1)!);
      if (p != null) return (p / 100.0).clamp(0.0, 1.0);
    }
  }
  return null;
}

IconData _pickSectionIcon(String title) {
  final t = title.toLowerCase();
  if (t.contains('场景') || t.contains('地点') || t.contains('时间') || t.contains('location')) {
    return Icons.place_outlined;
  }
  if (t.contains('着装') || t.contains('服饰') || t.contains('衣') || t.contains('outfit')) {
    return Icons.checkroom_rounded;
  }
  if (t.contains('生理') || t.contains('身体') || t.contains('健康') || t.contains('体')) {
    return Icons.monitor_heart_outlined;
  }
  if (t.contains('好感') || t.contains('关系') || t.contains('羁绊') || t.contains('love')) {
    return Icons.favorite_outline_rounded;
  }
  if (t.contains('背包') || t.contains('物品') || t.contains('道具') || t.contains('inventory')) {
    return Icons.inventory_2_outlined;
  }
  if (t.contains('任务') || t.contains('目标') || t.contains('quest')) {
    return Icons.flag_outlined;
  }
  return Icons.auto_awesome_outlined;
}
