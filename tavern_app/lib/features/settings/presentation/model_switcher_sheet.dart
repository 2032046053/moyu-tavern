import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../chat/presentation/chat_controller.dart';
import 'local_subscription_dialog.dart';

/// 通用「搜索与切换大模型」底部弹窗（可用于全局设置页与对话页面）
Future<String?> showModelSwitcherSheet(
  BuildContext context,
  WidgetRef ref, {
  String? characterId,
  List<LlmModelOption>? initialModels,
  String? currentModel,
  bool saveImmediately = true,
  String queryBaseUrl = '',
  String queryApiKey = '',
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ModelSwitcherSheet(
      characterId: characterId,
      initialModels: initialModels,
      currentModel: currentModel,
      saveImmediately: saveImmediately,
      queryBaseUrl: queryBaseUrl,
      queryApiKey: queryApiKey,
    ),
  );
}

class _ModelSwitcherSheet extends ConsumerStatefulWidget {
  const _ModelSwitcherSheet({
    this.characterId,
    this.initialModels,
    this.currentModel,
    required this.saveImmediately,
    required this.queryBaseUrl,
    required this.queryApiKey,
  });

  final String? characterId;
  final List<LlmModelOption>? initialModels;
  final String? currentModel;
  final bool saveImmediately;
  final String queryBaseUrl;
  final String queryApiKey;

  @override
  ConsumerState<_ModelSwitcherSheet> createState() =>
      _ModelSwitcherSheetState();
}

class _ModelSwitcherSheetState extends ConsumerState<_ModelSwitcherSheet> {
  final _searchCtrl = TextEditingController();
  final _customCtrl = TextEditingController();
  List<LlmModelOption> _models = [];
  List<Map<String, dynamic>> _officialModels = [];
  bool _officialLoading = false;
  String? _officialLoadError;
  double _walletBalance = 0.0;
  bool _loading = false;
  String? _switchingKey;
  String? _error;

  bool _isSwitching(String key) => _switchingKey == key;

  @override
  void initState() {
    super.initState();
    final user = ref.read(authControllerProvider).user;
    _walletBalance = user?.walletBalance ?? 0.0;
    if (widget.initialModels != null && widget.initialModels!.isNotEmpty) {
      _models = [...widget.initialModels!];
    } else if (user != null && user.savedLlmModels.isNotEmpty) {
      _models = user.enabledSavedLlmModels
          .map((m) => LlmModelOption(id: m.model, contextTokens: m.contextTokens))
          .toList();
    } else {
      final saved = user?.availableLlmModels ?? const <String>[];
      _models = saved
          .map((id) => LlmModelOption(id: id, contextTokens: _guessCtx(id)))
          .toList();
    }
    if (widget.saveImmediately) {
      Future.microtask(_loadOfficialModels);
    }
    final hasAnySavedEntries = (user?.savedLlmModels.isNotEmpty ?? false);
    if (_models.isEmpty && !hasAnySavedEntries) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshModels();
      });
    }
  }

  Future<void> _loadOfficialModels() async {
    if (!TavernApiClient.instance.hasToken) return;
    if (mounted) {
      setState(() {
        _officialLoading = true;
        _officialLoadError = null;
      });
    }
    try {
      final res = await TavernApiClient.instance.getJson('/api/wallet/summary');
      if (!mounted) return;
      setState(() {
        _officialLoading = false;
        _officialLoadError = null;
        _walletBalance = (res['balance'] as num?)?.toDouble() ?? _walletBalance;
        _officialModels = (res['officialModels'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _officialLoading = false;
        _officialLoadError = '官方模型加载失败，点击重试';
      });
    }
  }

  Future<void> _selectOfficialModel(String omId, String displayName) async {
    final key = 'official:$omId';
    if (_switchingKey != null) return;

    Map<String, dynamic>? matched;
    for (final m in _officialModels) {
      if ((m['id'] ?? '').toString() == omId) {
        matched = m;
        break;
      }
    }
    final inP = (matched?['inputPricePerM'] as num?)?.toDouble() ?? 0.0;
    final cacheP =
        (matched?['cachedInputPricePerM'] as num?)?.toDouble() ?? 0.0;
    final outP = (matched?['outputPricePerM'] as num?)?.toDouble() ?? 0.0;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('切换官方模型：$displayName'),
        content: Text(
          '作用域：对当前账号全部角色会话生效（将从本地钱包余额按量扣费）\n\n'
          '输入：¥$inP / 百万 Token\n'
          '缓存命中：¥$cacheP / 百万 Token\n'
          '输出：¥$outP / 百万 Token\n'
          '当前钱包余额：¥${_walletBalance.toStringAsFixed(2)}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认切换'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _switchingKey = key;
      _error = null;
    });
    try {
      final err = await ref
          .read(authControllerProvider.notifier)
          .selectLlmChannel(channelMode: 'official', officialModelId: omId);
      if (!mounted) return;
      if (err != null) {
        setState(() => _error = err);
        return;
      }
      if (localSubscriptionManager.state.isActive) {
        localSubscriptionManager.disconnect();
      }
      if (widget.characterId != null && widget.characterId!.isNotEmpty) {
        await ref
            .read(chatSessionProvider(widget.characterId!).notifier)
            .refreshRemoteSession();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已切换为官方自带模型：$displayName（全局账号生效）'),
          duration: const Duration(seconds: 2),
        ),
      );
      Navigator.of(context).pop(displayName);
    } catch (e) {
      if (mounted) {
        setState(() => _error = '模型切换失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _switchingKey = null);
      }
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _customCtrl.dispose();
    super.dispose();
  }

  static int _guessCtx(String id) {
    final m = id.toLowerCase();
    if (m.contains('1m') || m.contains('gemini') || m.contains('gpt-4.1')) {
      return 1048576;
    }
    if (m.contains('512k')) return 524288;
    if (m.contains('256k')) return 262144;
    if (m.contains('claude') || m.contains('200k') || m.contains('kimi')) {
      return 200000;
    }
    return 131072;
  }

  Future<void> _refreshModels() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await ref
        .read(authControllerProvider.notifier)
        .fetchAvailableLlmModels(
          baseUrl: widget.queryBaseUrl,
          apiKey: widget.queryApiKey,
        );
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.error != null) {
        _error = res.error;
      } else {
        _models = res.models;
      }
    });
  }

  Future<void> _selectGlobalDefaultModel(GlobalDefaultLlmInfo globalLlm) async {
    final key = 'global:${globalLlm.model}';
    if (_switchingKey != null) return;
    if (widget.saveImmediately) {
      setState(() {
        _switchingKey = key;
        _error = null;
      });
      try {
        final err = await ref
            .read(authControllerProvider.notifier)
            .useGlobalDefaultLlm(modelName: globalLlm.model);
        if (!mounted) return;
        if (err != null) {
          setState(() => _error = err);
          return;
        }
        if (localSubscriptionManager.state.isActive) {
          localSubscriptionManager.disconnect();
        }
        if (widget.characterId != null && widget.characterId!.isNotEmpty) {
          await ref
              .read(chatSessionProvider(widget.characterId!).notifier)
              .refreshRemoteSession();
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已切换为全局保存模型兜底：${globalLlm.model}'),
            duration: const Duration(seconds: 2),
          ),
        );
      } catch (e) {
        if (mounted) setState(() => _error = '模型切换失败：$e');
        return;
      } finally {
        if (mounted) setState(() => _switchingKey = null);
      }
    }
    if (mounted) {
      Navigator.of(context).pop(globalLlm.model);
    }
  }

  Future<void> _selectSavedModelItem(SavedLlmModelItem item) async {
    final key = 'saved:${item.id}';
    if (_switchingKey != null) return;
    if (widget.saveImmediately) {
      setState(() {
        _switchingKey = key;
        _error = null;
      });
      try {
        final err = await ref
            .read(authControllerProvider.notifier)
            .updateSavedLlmModel(item.id, activate: true);
        if (!mounted) return;
        if (err != null) {
          setState(() => _error = err);
          return;
        }
        if (localSubscriptionManager.state.isActive) {
          localSubscriptionManager.disconnect();
        }
        if (widget.characterId != null && widget.characterId!.isNotEmpty) {
          await ref
              .read(chatSessionProvider(widget.characterId!).notifier)
              .refreshRemoteSession();
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已切换对话模型为 ${item.model}（${item.hostSummary}）'),
            duration: const Duration(seconds: 2),
          ),
        );
      } catch (e) {
        if (mounted) setState(() => _error = '模型切换失败：$e');
        return;
      } finally {
        if (mounted) setState(() => _switchingKey = null);
      }
    }
    if (mounted) {
      Navigator.of(context).pop(item.model);
    }
  }

  Future<void> _selectModel(String modelId) async {
    final clean = modelId.trim();
    if (clean.isEmpty || _switchingKey != null) return;
    final key = 'model:$clean';
    if (widget.saveImmediately) {
      setState(() {
        _switchingKey = key;
        _error = null;
      });
      try {
        final err = await ref
            .read(authControllerProvider.notifier)
            .switchActiveModel(clean);
        if (!mounted) return;
        if (err != null) {
          setState(() => _error = err);
          return;
        }
        if (localSubscriptionManager.state.isActive) {
          localSubscriptionManager.disconnect();
        }
        if (widget.characterId != null && widget.characterId!.isNotEmpty) {
          await ref
              .read(chatSessionProvider(widget.characterId!).notifier)
              .refreshRemoteSession();
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已切换对话模型为 $clean'),
            duration: const Duration(seconds: 2),
          ),
        );
      } catch (e) {
        if (mounted) setState(() => _error = '模型切换失败：$e');
        return;
      } finally {
        if (mounted) setState(() => _switchingKey = null);
      }
    }
    if (mounted) {
      Navigator.of(context).pop(clean);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final user = ref.watch(authControllerProvider).user;
    final enabledSaved = user?.enabledSavedLlmModels ?? const <SavedLlmModelItem>[];
    final useSavedCards =
        widget.saveImmediately &&
        widget.initialModels == null &&
        (user?.savedLlmModels.isNotEmpty ?? false);
    final globalLlm = user?.globalDefaultLlm ?? GlobalDefaultLlmInfo.fallback;
    final activeModel = widget.currentModel ??
        (user?.llmChannelMode != 'official' && globalLlm.isActive
            ? '${globalLlm.model}（全局兜底）'
            : (user?.customLlmModel.isNotEmpty == true
                ? user!.customLlmModel
                : globalLlm.model));
    final q = _searchCtrl.text.trim().toLowerCase();
    final filteredSaved = q.isEmpty
        ? enabledSaved
        : enabledSaved
            .where(
              (m) =>
                  m.model.toLowerCase().contains(q) ||
                  m.label.toLowerCase().contains(q) ||
                  m.hostSummary.toLowerCase().contains(q),
            )
            .toList();
    final filtered = q.isEmpty
        ? _models
        : _models.where((m) => m.id.toLowerCase().contains(q)).toList();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '选择与切换大模型',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          if (activeModel.isNotEmpty)
                            Text(
                              '当前使用：$activeModel',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.6,
                                color: tokens.accent,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (!useSavedCards)
                      TextButton.icon(
                        onPressed: _loading ? null : _refreshModels,
                        icon: _loading
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh_rounded, size: 17),
                        label: const Text('刷新列表'),
                      ),
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        context.push('/model-hub');
                      },
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: const Text('管理模型'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    hintText: '搜索模型名称（如 claude / gemini / deepseek）…',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_error != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withOpacityCompat(0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.redAccent.withOpacityCompat(0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: Colors.redAccent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.redAccent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (widget.saveImmediately && supportsLocalSubscription)
                ValueListenableBuilder<LocalSubscriptionState>(
                  valueListenable: localSubscriptionManager.stateNotifier,
                  builder: (context, subState, _) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
                        decoration: BoxDecoration(
                          color: tokens.accent.withOpacityCompat(
                            subState.isActive ? 0.14 : 0.07,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: tokens.accent.withOpacityCompat(
                              subState.isActive ? 0.42 : 0.22,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  subState.isChatGpt
                                      ? Icons.computer_rounded
                                      : Icons.auto_awesome_rounded,
                                  size: 15,
                                  color: tokens.accent,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    subState.needsChatGptReconnect
                                        ? '本机 ChatGPT 需重新接入'
                                        : subState.isActive
                                            ? '本机直连已启用：${subState.kind.shortBadge} · ${subState.activeModelName}'
                                            : '本机订阅通道（原客户端直连，不扣钱包）',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                                if (subState.isActive)
                                  TextButton(
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      foregroundColor: Colors.redAccent,
                                    ),
                                    onPressed: () {
                                      localSubscriptionManager.disconnect();
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                          content: Text('已断开本机订阅，切回云端/API 模型'),
                                          duration: Duration(seconds: 2),
                                        ),
                                      );
                                    },
                                    child: const Text(
                                      '断开',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (subState.isActive && subState.models.isNotEmpty)
                              Builder(
                                builder: (context) {
                                  final searchQ =
                                      _searchCtrl.text.trim().toLowerCase();
                                  final matched = searchQ.isEmpty
                                      ? subState.models
                                      : subState.models
                                          .where((m) =>
                                              m.name
                                                  .toLowerCase()
                                                  .contains(searchQ) ||
                                              m.id
                                                  .toLowerCase()
                                                  .contains(searchQ))
                                          .toList();
                                  final shown = searchQ.isEmpty
                                      ? matched.take(8).toList()
                                      : matched;
                                  final hasMore =
                                      searchQ.isEmpty && matched.length > 8;
                                  return Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      ...shown.map((m) {
                                        final selected =
                                            m.id == subState.activeModelId;
                                        return ChoiceChip(
                                          visualDensity: VisualDensity.compact,
                                          selected: selected,
                                          label: Text(
                                            m.name,
                                            style:
                                                const TextStyle(fontSize: 11.5),
                                          ),
                                          onSelected: (_) {
                                            localSubscriptionManager
                                                .selectModel(m);
                                            Navigator.of(context).pop(m.id);
                                          },
                                        );
                                      }),
                                      if (hasMore)
                                        ActionChip(
                                          visualDensity: VisualDensity.compact,
                                          avatar: const Icon(
                                            Icons.more_horiz_rounded,
                                            size: 14,
                                          ),
                                          label: Text(
                                            '全部 ${subState.models.length} 个模型…',
                                            style:
                                                const TextStyle(fontSize: 11.5),
                                          ),
                                          onPressed: () async {
                                            final ok =
                                                await showLocalSubscriptionDialog(
                                              context,
                                              kind: subState.kind,
                                            );
                                            if (ok &&
                                                context.mounted &&
                                                localSubscriptionManager
                                                    .state.isActive) {
                                              Navigator.of(context).pop(
                                                localSubscriptionManager
                                                    .state.activeModelId,
                                              );
                                            }
                                          },
                                        ),
                                      ActionChip(
                                        visualDensity: VisualDensity.compact,
                                        avatar: Icon(
                                          subState.isGemini
                                              ? Icons.computer_rounded
                                              : Icons.auto_awesome_rounded,
                                          size: 13.5,
                                        ),
                                        label: Text(
                                          subState.isGemini
                                              ? '改用 ChatGPT'
                                              : '改用 Gemini',
                                          style:
                                              const TextStyle(fontSize: 11.4),
                                        ),
                                        onPressed: () async {
                                          final nextKind = subState.isGemini
                                              ? LocalSubscriptionKind.chatgpt
                                              : LocalSubscriptionKind.gemini;
                                          final ok =
                                              await showLocalSubscriptionDialog(
                                            context,
                                            kind: nextKind,
                                          );
                                          if (ok &&
                                              context.mounted &&
                                              localSubscriptionManager
                                                  .state.isActive) {
                                            Navigator.of(context).pop(
                                              localSubscriptionManager
                                                  .state.activeModelId,
                                            );
                                          }
                                        },
                                      ),
                                    ],
                                  );
                                },
                              )
                            else
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    avatar: const Icon(
                                      Icons.auto_awesome_rounded,
                                      size: 14,
                                    ),
                                    label: const Text(
                                      '接入 Gemini 订阅',
                                      style: TextStyle(fontSize: 11.8),
                                    ),
                                    onPressed: () async {
                                      final ok =
                                          await showLocalSubscriptionDialog(
                                        context,
                                        kind: LocalSubscriptionKind.gemini,
                                      );
                                      if (ok &&
                                          context.mounted &&
                                          localSubscriptionManager
                                              .state.isActive) {
                                        Navigator.of(context).pop(
                                          localSubscriptionManager
                                              .state.activeModelId,
                                        );
                                      }
                                    },
                                  ),
                                  ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    avatar: const Icon(
                                      Icons.computer_rounded,
                                      size: 14,
                                    ),
                                    label: const Text(
                                      '接入 ChatGPT 订阅',
                                      style: TextStyle(fontSize: 11.8),
                                    ),
                                    onPressed: () async {
                                      final ok =
                                          await showLocalSubscriptionDialog(
                                        context,
                                        kind: LocalSubscriptionKind.chatgpt,
                                      );
                                      if (ok &&
                                          context.mounted &&
                                          localSubscriptionManager
                                              .state.isActive) {
                                        Navigator.of(context).pop(
                                          localSubscriptionManager
                                              .state.activeModelId,
                                        );
                                      }
                                    },
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              if (widget.saveImmediately)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '全局保存模型（永久兜底）',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: tokens.accent,
                            ),
                          ),
                          if (_officialModels.isNotEmpty) ...[
                            const Spacer(),
                            Text(
                              '余额 ¥${_walletBalance.toStringAsFixed(2)}',
                              style: TextStyle(
                                fontSize: 12.6,
                                color: tokens.secondaryText,
                              ),
                            ),
                            const SizedBox(width: 6),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                Navigator.pop(context);
                                context.push('/wallet');
                              },
                              child: const Text(
                                '去充值 / 兑换券',
                                style: TextStyle(fontSize: 12.6),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (_officialLoadError != null && _officialModels.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.cloud_off_rounded,
                                size: 14,
                                color: Colors.orangeAccent,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _officialLoadError!,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Colors.orangeAccent,
                                  ),
                                ),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: _officialLoading
                                    ? null
                                    : _loadOfficialModels,
                                child: const Text(
                                  '重试',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          ...(user?.effectiveGlobalDefaultLlms ?? [globalLlm])
                              .asMap()
                              .entries
                              .map((entry) {
                            final idx = entry.key;
                            final gm = entry.value;
                            final switching =
                                _isSwitching('global:${gm.model}');
                            return ChoiceChip(
                              key: idx == 0
                                  ? const Key('switcher_global_default_llm_chip')
                                  : Key('switcher_global_default_llm_chip_${gm.model}'),
                              avatar: switching
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Icon(
                                      Icons.shield_rounded,
                                      size: 15,
                                      color: gm.isActive
                                          ? tokens.accent
                                          : tokens.secondaryText,
                                    ),
                              label: Text(
                                '${gm.model} · 全局兜底',
                                style: TextStyle(
                                  fontSize: 12.6,
                                  fontWeight: gm.isActive
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              selected: gm.isActive,
                              visualDensity: VisualDensity.compact,
                              onSelected: _switchingKey != null
                                  ? null
                                  : (_) => _selectGlobalDefaultModel(gm),
                            );
                          }),
                          ..._officialModels.map((om) {
                            final id = (om['id'] ?? '').toString();
                            final dName = (om['displayName'] ?? '').toString();
                            final inP =
                                (om['inputPricePerM'] as num?)?.toDouble() ?? 0;
                            final isSelected =
                                user?.llmChannelMode == 'official' &&
                                user?.officialModelId == id;
                            final switching = _isSwitching('official:$id');
                            return ChoiceChip(
                              avatar: switching
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : null,
                              label: Text(
                                '$dName (¥$inP/M)',
                                style: TextStyle(
                                  fontSize: 12.6,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              selected: isSelected,
                              visualDensity: VisualDensity.compact,
                              onSelected: _switchingKey != null
                                  ? null
                                  : (_) => _selectOfficialModel(id, dName),
                            );
                          }),
                        ],
                      ),
                      const Divider(height: 16),
                    ],
                  ),
                ),
              if (useSavedCards)
                if (filteredSaved.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
                    child: Column(
                      children: [
                        Text(
                          enabledSaved.isEmpty
                              ? '你保存的个人对话模型目前都已关闭，请前往「模型与语音接口」开启或添加新模型。'
                              : '未找到匹配的已启用模型',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: () {
                            Navigator.pop(context);
                            context.push('/model-hub');
                          },
                          icon: const Icon(Icons.hub_outlined, size: 17),
                          label: const Text('前往模型与语音接口'),
                        ),
                      ],
                    ),
                  )
                else
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                      itemCount: filteredSaved.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = filteredSaved[index];
                        final isSelected =
                            user?.llmChannelMode != 'official' &&
                            !globalLlm.isActive &&
                            (item.isActive ||
                                item.id == user?.activeSavedLlmId);
                        final switching = _isSwitching('saved:${item.id}');
                        return ListTile(
                          dense: true,
                          enabled: _switchingKey == null || switching,
                          leading: switching
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  isSelected
                                      ? Icons.check_circle_rounded
                                      : Icons.auto_awesome_outlined,
                                  size: 19,
                                  color: isSelected
                                      ? tokens.accent
                                      : tokens.secondaryText,
                                ),
                          title: Text(
                            item.model,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: isSelected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: tokens.primaryText,
                            ),
                          ),
                          subtitle: Text(
                            '${item.hostSummary}${item.apiKeyMasked.isNotEmpty ? ' · ${item.apiKeyMasked}' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.2,
                              color: tokens.secondaryText,
                            ),
                          ),
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent.withOpacityCompat(0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              item.contextBadge,
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w700,
                                color: tokens.accent,
                              ),
                            ),
                          ),
                          onTap: _switchingKey != null
                              ? null
                              : () => _selectSavedModelItem(item),
                        );
                      },
                    )
              else if (filtered.isEmpty && !_loading)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                  child: Column(
                    children: [
                      Text(
                        _models.isEmpty
                            ? '暂未配置个人对话模型，请前往「模型与语音接口」勾选保存喜欢的模型，或手动输入模型名'
                            : '未找到匹配的模型',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _customCtrl,
                              style: TextStyle(
                                fontSize: 13,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: '或手动输入模型名后点击应用',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: _switchingKey != null
                                ? null
                                : () => _selectModel(_customCtrl.text),
                            child: _switchingKey != null &&
                                    _switchingKey!.startsWith('model:')
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('应用'),
                          ),
                        ],
                      ),
                    ],
                  ),
                )
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final m = filtered[index];
                      final isSelected = m.id == activeModel;
                      final switching = _isSwitching('model:${m.id}');
                      return ListTile(
                        dense: true,
                        enabled: _switchingKey == null || switching,
                        leading: switching
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                isSelected
                                    ? Icons.check_circle_rounded
                                    : Icons.auto_awesome_outlined,
                                size: 19,
                                color: isSelected
                                    ? tokens.accent
                                    : tokens.secondaryText,
                              ),
                        title: Text(
                          m.id,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                            color: tokens.primaryText,
                          ),
                        ),
                        trailing: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.accent.withOpacityCompat(0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            m.contextBadge,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w700,
                              color: tokens.accent,
                            ),
                          ),
                        ),
                        onTap: _switchingKey != null
                            ? null
                            : () => _selectModel(m.id),
                      );
                    },
                  ),
                    ],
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
