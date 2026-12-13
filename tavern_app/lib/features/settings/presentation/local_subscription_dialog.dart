import 'package:flutter/material.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';

/// 在现有客户端内直接接入/切换/断开本机订阅（Gemini / ChatGPT），绝不另开新客户端窗口。
Future<bool> showLocalSubscriptionDialog(
  BuildContext context, {
  required LocalSubscriptionKind kind,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _LocalSubscriptionDialog(kind: kind),
  );
  return result == true;
}

class _LocalSubscriptionDialog extends StatefulWidget {
  const _LocalSubscriptionDialog({required this.kind});

  final LocalSubscriptionKind kind;

  @override
  State<_LocalSubscriptionDialog> createState() =>
      _LocalSubscriptionDialogState();
}

class _LocalSubscriptionDialogState extends State<_LocalSubscriptionDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  bool _loading = false;
  String _status = '';
  String? _error;
  List<LocalSubscriptionModel> _models = const [];
  Map<String, dynamic>? _quota;
  String _accountSummary = '';

  bool get _isGemini => widget.kind == LocalSubscriptionKind.gemini;

  bool _activated = false;

  @override
  void initState() {
    super.initState();
    localSubscriptionManager.stateNotifier.addListener(_onManagerStateChanged);
    final current = localSubscriptionManager.state;
    if (current.kind == widget.kind &&
        current.models.isNotEmpty &&
        (_isGemini || localSubscriptionManager.isChatGptBridgeReady)) {
      _models = current.models;
      _quota = current.quota;
      _accountSummary = current.accountSummary;
    } else {
      Future.microtask(_connect);
    }
  }

  void _onManagerStateChanged() {
    if (!mounted) return;
    if (!_isGemini &&
        !_loading &&
        _models.isNotEmpty &&
        !localSubscriptionManager.isChatGptBridgeReady) {
      setState(() {
        _models = const [];
        _error = '本机 ChatGPT 桥接已断开，请重新点击连接并授权';
      });
    }
  }

  @override
  void dispose() {
    localSubscriptionManager.stateNotifier
        .removeListener(_onManagerStateChanged);
    if (!_activated) {
      localSubscriptionManager.cancelPendingConnect();
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _status = _isGemini
          ? '正在检测本机反重力 CLI（agy）…'
          : '请在打开的浏览器中完成 ChatGPT 授权…';
    });
    try {
      final res = _isGemini
          ? await localSubscriptionManager.connectGemini(
              onStatus: (s) {
                if (mounted) setState(() => _status = s);
              },
            )
          : await localSubscriptionManager.connectChatGpt(
              onStatus: (s) {
                if (mounted) setState(() => _status = s);
              },
            );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _models = res.models;
        _quota = res.quota;
        _accountSummary = res.accountSummary;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  void _activate(LocalSubscriptionModel model) {
    if (_isGemini) {
      localSubscriptionManager.activateGemini(
        model,
        allModels: _models,
        quota: _quota,
        accountSummary: _accountSummary,
      );
    } else {
      final ok = localSubscriptionManager.activateChatGpt(
        model,
        allModels: _models,
      );
      if (!ok) {
        setState(() {
          _models = const [];
          _error = '本机 ChatGPT 桥接已失效，请重新完成浏览器授权后再选择模型';
        });
        return;
      }
    }
    _activated = true;
    Navigator.of(context).pop(true);
  }

  String _formatPct(dynamic frac) {
    final f = double.tryParse(frac?.toString() ?? '');
    if (f == null) return '—';
    return '${(f * 100).round()}%';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final current = localSubscriptionManager.state;
    final isAlreadyActive = current.kind == widget.kind && current.isActive;
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _models
        : _models
            .where((m) =>
                m.name.toLowerCase().contains(q) ||
                m.id.toLowerCase().contains(q))
            .toList();

    return Dialog(
      backgroundColor: tokens.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: tokens.glassBorder.withOpacityCompat(0.6)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 620),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: tokens.accent.withOpacityCompat(0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      _isGemini
                          ? Icons.auto_awesome_rounded
                          : Icons.computer_rounded,
                      color: tokens.accent,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isGemini
                              ? '接入 Gemini 订阅（原客户端直连）'
                              : '接入 ChatGPT 订阅（原客户端直连）',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '继续使用当前账号、全部角色卡、世界书与云端聊天记录，对话走本机订阅额度且不扣钱包',
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ],
              ),
              if (_accountSummary.isNotEmpty || _quota != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: tokens.accent.withOpacityCompat(0.10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: tokens.accent.withOpacityCompat(0.24),
                    ),
                  ),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_accountSummary.isNotEmpty)
                        Text(
                          _accountSummary,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.primaryText,
                          ),
                        ),
                      if (_quota != null)
                        Text(
                          '5 小时剩余 ${_formatPct(_quota!['remaining_5h_fraction'])} | 周额度剩余 ${_formatPct(_quota!['remaining_weekly_fraction'])}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: tokens.accent,
                          ),
                        ),
                      if (_isGemini)
                        Text(
                          '提示：接入后点击窗口顶栏或悬浮额度胶囊，可自定义颜色、透明度与自由拖拽/贴边停靠',
                          style: TextStyle(
                            fontSize: 11.2,
                            color: tokens.secondaryText,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (_loading) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      const LinearProgressIndicator(),
                      const SizedBox(height: 14),
                      Text(
                        _status,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withOpacityCompat(0.10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.redAccent.withOpacityCompat(0.35),
                    ),
                  ),
                  child: Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _connect,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重新检测并授权'),
                ),
              ] else ...[
                if (_models.length > 6) ...[
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '搜索模型名或 ID…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => Divider(
                      height: 1,
                      color: tokens.glassBorder.withOpacityCompat(0.3),
                    ),
                    itemBuilder: (_, idx) {
                      final m = filtered[idx];
                      final selected =
                          isAlreadyActive && current.activeModelId == m.id;
                      return ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        selected: selected,
                        selectedTileColor:
                            tokens.accent.withOpacityCompat(0.12),
                        title: Text(
                          m.name,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            color: tokens.primaryText,
                          ),
                        ),
                        subtitle: Text(
                          '${m.id} | ${LlmModelOption.formatContextBadge(m.inferredContextTokens)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                        trailing: selected
                            ? Icon(
                                Icons.check_circle_rounded,
                                size: 18,
                                color: tokens.accent,
                              )
                            : const Icon(Icons.chevron_right_rounded, size: 18),
                        onTap: () => _activate(m),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (!_loading && _models.isNotEmpty)
                    TextButton.icon(
                      onPressed: _connect,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('刷新列表'),
                    ),
                  const Spacer(),
                  if (isAlreadyActive)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                      ),
                      onPressed: () {
                        localSubscriptionManager.disconnect();
                        Navigator.of(context).pop(true);
                      },
                      icon: const Icon(Icons.link_off_rounded, size: 16),
                      label: const Text('断开并切回云端'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
