import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';

/// 我的钱包、兑换券、官方自带模型定价与每次调用扣费账单页
class WalletScreen extends ConsumerStatefulWidget {
  const WalletScreen({super.key});

  @override
  ConsumerState<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends ConsumerState<WalletScreen> {
  final _codeCtrl = TextEditingController();
  bool _loading = true;
  bool _redeeming = false;
  String? _loadError;
  String? _switchingModelId;
  String _transactionFilter = 'all';
  final Set<String> _expandedTransactions = <String>{};
  double _balance = 0.0;
  double _totalRecharged = 0.0;
  double _totalSpent = 0.0;
  String _channelMode = 'custom';
  String _officialModelId = '';
  List<Map<String, dynamic>> _officialModels = [];
  List<Map<String, dynamic>> _transactions = [];

  static const Map<String, String> _transactionFilters = {
    'all': '全部',
    'usage': '消耗',
    'recharge': '充值',
    'voucher': '兑换券',
    'gift': '赠送',
    'refund': '退款',
  };

  List<Map<String, dynamic>> get _visibleTransactions {
    if (_transactionFilter == 'all') return _transactions;
    return _transactions
        .where((tx) => (tx['txType'] ?? '').toString() == _transactionFilter)
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSummary() async {
    if (!TavernApiClient.instance.hasToken) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = null;
        });
      }
      return;
    }
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final res = await TavernApiClient.instance.getJson('/api/wallet/summary');
      if (!mounted) return;
      setState(() {
        _balance = (res['balance'] as num?)?.toDouble() ?? 0.0;
        _totalRecharged = (res['totalRecharged'] as num?)?.toDouble() ?? 0.0;
        _totalSpent = (res['totalSpent'] as num?)?.toDouble() ?? 0.0;
        _channelMode = (res['channelMode'] ?? 'custom').toString();
        _officialModelId = (res['officialModelId'] ?? '').toString();
        _officialModels = (res['officialModels'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        _transactions = (res['transactions'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        _loadError = null;
      });
      ref.read(authControllerProvider.notifier).refreshProfile();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _loadError = '钱包账单加载失败：${e.message}');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loadError = '网络异常，钱包账单加载失败，请检查网络后重试');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _confirmRedeem() async {
    final code = _codeCtrl.text.trim();
    if (code.isEmpty || _redeeming) return;
    final tail =
        code.length > 4 ? '****${code.substring(code.length - 4)}' : code;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认核销兑换券'),
        content: Text('即将兑换券码：$code（尾号 $tail）\n\n核销成功后金额即时入账且不可撤销，是否继续？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认兑换'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _handleRedeem();
    }
  }

  Future<void> _handleRedeem() async {
    final code = _codeCtrl.text.trim();
    if (code.isEmpty || _redeeming) return;
    setState(() => _redeeming = true);
    try {
      final res = await TavernApiClient.instance
          .postJson('/api/wallet/redeem', {'code': code});
      if (!mounted) return;
      _codeCtrl.clear();
      final amt = (res['amount'] as num?)?.toDouble() ?? 0.0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('兑换成功！已入账 ¥${amt.toStringAsFixed(4)}')),
      );
      await _loadSummary();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('兑换失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _redeeming = false);
    }
  }

  Future<void> _selectOfficialModel(String modelId, String displayName) async {
    if (_switchingModelId != null) return;
    setState(() => _switchingModelId = modelId);
    try {
      final err = await ref
          .read(authControllerProvider.notifier)
          .selectLlmChannel(channelMode: 'official', officialModelId: modelId);
      if (!mounted) return;
      if (err != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(err)));
        return;
      }
      // 切至云端官方模型后立即断开本机订阅，避免实际对话仍走本机通道
      if (localSubscriptionManager.state.isActive) {
        localSubscriptionManager.disconnect();
      }
      setState(() {
        _channelMode = 'official';
        _officialModelId = modelId;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已切换为官方自带模型：$displayName（将从钱包按量扣费）')),
      );
    } finally {
      if (mounted) setState(() => _switchingModelId = null);
    }
  }

  Widget _buildLoadErrorCard(TavernThemeTokens tokens) {
    return Container(
      key: const Key('wallet_load_error_card'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.redAccent.withOpacityCompat(0.5)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: Colors.redAccent,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _loadError ?? '钱包数据加载失败',
              style: TextStyle(fontSize: 12.6, color: tokens.primaryText),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            onPressed: _loading ? null : _loadSummary,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildTransactionFilterBar(TavernThemeTokens tokens) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final entry in _transactionFilters.entries)
          ChoiceChip(
            label: Text(
              entry.value,
              style: TextStyle(
                fontSize: 12,
                fontWeight: _transactionFilter == entry.key
                    ? FontWeight.w700
                    : FontWeight.w500,
              ),
            ),
            selected: _transactionFilter == entry.key,
            visualDensity: VisualDensity.compact,
            onSelected: (_) {
              setState(() => _transactionFilter = entry.key);
            },
          ),
      ],
    );
  }

  String _formatCtx(int tokens) {
    if (tokens >= 1000000) return '${(tokens / 1048576.0).round()}M';
    if (tokens == 200000) return '200K';
    return '${(tokens / 1024.0).round()}K';
  }

  String _txTypeLabel(String type) => switch (type) {
        'recharge' => '钱包充值',
        'gift' => '官方赠送',
        'voucher' => '兑换券入账',
        'refund' => '退款扣回',
        'usage' => '模型调用扣费',
        _ => type,
      };

  Widget _buildBalanceCard(TavernThemeTokens tokens) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tokens.accent,
            Color.lerp(tokens.accent, tokens.secondaryAccent, 0.35)!,
            Color.lerp(tokens.accent, Colors.black, 0.25)!,
          ],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: Colors.white.withOpacityCompat(0.24),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: tokens.accent.withOpacityCompat(0.28),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '当前可用钱包余额 (RMB)',
            style: TextStyle(fontSize: 12.5, color: Colors.white70),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              '¥${_balance.toStringAsFixed(4)}',
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w800,
                color: Colors.white,
                letterSpacing: 0.4,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacityCompat(0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '累计入账',
                        style: TextStyle(fontSize: 11.6, color: Colors.white70),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '¥${_totalRecharged.toStringAsFixed(4)}',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacityCompat(0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '累计模型消耗',
                        style: TextStyle(fontSize: 11.6, color: Colors.white70),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '¥${_totalSpent.toStringAsFixed(4)}',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRedeemCard(TavernThemeTokens tokens) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '兑换券 / 充值卡兑换',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codeCtrl,
                  textCapitalization: TextCapitalization.characters,
                  style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '输入券码（如 MOYU-XXXX-XXXX）',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: _redeeming ? null : _confirmRedeem,
                child: Text(_redeeming ? '兑换中…' : '兑换'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOfficialModelTile(
    TavernThemeTokens tokens,
    Map<String, dynamic> m,
  ) {
    final id = (m['id'] ?? '').toString();
    final name = (m['displayName'] ?? '').toString();
    final modelName = (m['modelName'] ?? '').toString();
    final ctx = (m['contextLimitTokens'] as num?)?.toInt() ?? 131072;
    final inPrice = (m['inputPricePerM'] as num?)?.toDouble() ?? 0.0;
    final cachePrice = (m['cachedInputPricePerM'] as num?)?.toDouble() ?? 0.0;
    final outPrice = (m['outputPricePerM'] as num?)?.toDouble() ?? 0.0;
    final isActive = _channelMode == 'official' && _officialModelId == id;
    final isSwitching = _switchingModelId == id;

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: isActive ? tokens.accent : tokens.glassBorder,
          width: isActive ? 1.8 : 1.0,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        _formatCtx(ctx),
                        style: TextStyle(
                          fontSize: 11.6,
                          fontWeight: FontWeight.w700,
                          color: tokens.accent,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  modelName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
                ),
                const SizedBox(height: 5),
                Text(
                  '输入 ¥$inPrice | 缓存命中 ¥$cachePrice | 输出 ¥$outPrice /百万Token',
                  style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: tokens.accent,
              foregroundColor: Colors.white,
              disabledBackgroundColor: tokens.accent.withOpacityCompat(0.16),
              disabledForegroundColor: tokens.accent,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: (isActive || _switchingModelId != null)
                ? null
                : () => _selectOfficialModel(id, name),
            child: isSwitching
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(isActive ? '使用中 ✓' : '选用'),
          ),
        ],
      ),
    );
  }

  Widget _buildTransactionTile(
    TavernThemeTokens tokens,
    Map<String, dynamic> tx,
  ) {
    final txType = (tx['txType'] ?? '').toString();
    final amount = (tx['amount'] as num?)?.toDouble() ?? 0.0;
    final balAfter = (tx['balanceAfter'] as num?)?.toDouble() ?? 0.0;
    final desc = (tx['description'] ?? '').toString();
    final isUsage = txType == 'usage';
    final cacheHit = tx['cacheHit'] == true;
    final promptTok = (tx['promptTokens'] as num?)?.toInt() ?? 0;
    final cachedTok = (tx['cachedTokens'] as num?)?.toInt() ?? 0;
    final compTok = (tx['completionTokens'] as num?)?.toInt() ?? 0;
    final txId = (tx['id'] ?? tx['transactionId'] ?? '').toString().trim();
    final createdAt = (tx['createdAt'] ?? '').toString().trim();
    final expandKey =
        txId.isNotEmpty ? txId : '${txType}_${createdAt}_${amount}_$balAfter';
    final expanded = _expandedTransactions.contains(expandKey);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13),
          side: BorderSide(
            color: expanded
                ? tokens.accent.withOpacityCompat(0.45)
                : tokens.glassBorder,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            setState(() {
              if (expanded) {
                _expandedTransactions.remove(expandKey);
              } else {
                _expandedTransactions.add(expandKey);
              }
            });
          },
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        desc.isNotEmpty ? desc : _txTypeLabel(txType),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Text(
                      '${amount >= 0 ? "+" : ""}¥${amount.toStringAsFixed(isUsage ? 6 : 4)}',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: amount >= 0
                            ? const Color(0xFF10B981)
                            : const Color(0xFFEF4444),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 16,
                      color: tokens.secondaryText,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '余额 ¥${balAfter.toStringAsFixed(4)}',
                      style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
                    ),
                    if (isUsage)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: cacheHit
                              ? const Color(0xFF10B981).withOpacityCompat(0.16)
                              : tokens.glassBorder,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          cacheHit ? '⚡ 缓存命中 $cachedTok tok' : '未命中缓存',
                          style: TextStyle(
                            fontSize: 11.6,
                            fontWeight: FontWeight.w600,
                            color: cacheHit
                                ? const Color(0xFF10B981)
                                : tokens.secondaryText,
                          ),
                        ),
                      ),
                  ],
                ),
                if (isUsage) ...[
                  const SizedBox(height: 3),
                  Text(
                    '输入 $promptTok (缓存 $cachedTok) | 输出 $compTok Token',
                    style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
                  ),
                ],
                ClipRect(
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topLeft,
                    child: expanded
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Divider(height: 16),
                              Text(
                                '类型：${_txTypeLabel(txType)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              if (createdAt.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '时间：$createdAt',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                              if (isUsage) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '输入 Token：$promptTok | 缓存命中：$cachedTok | 输出 Token：$compTok',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                              if (txId.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '流水号：$txId',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '复制流水号',
                                      visualDensity: VisualDensity.compact,
                                      constraints: const BoxConstraints.tightFor(
                                        width: 28,
                                        height: 28,
                                      ),
                                      padding: EdgeInsets.zero,
                                      icon: Icon(
                                        Icons.copy_rounded,
                                        size: 15,
                                        color: tokens.accent,
                                      ),
                                      onPressed: () {
                                        Clipboard.setData(
                                          ClipboardData(text: txId),
                                        );
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text('流水号已复制到剪贴板'),
                                            duration: Duration(seconds: 2),
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGuestNotice(TavernThemeTokens tokens) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.12),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: TavernVectorIcon(
                    TavernVectorGlyph.wallet,
                    size: 28,
                    color: tokens.accent,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '请先登录正式账号后使用钱包、兑换券与官方自带模型功能。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: tokens.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final user = ref.watch(authControllerProvider).user;
    final isDesktop = isDesktopTavernLayout(context);

    if (isDesktop) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1180,
          stageKey: const Key('desktop_wallet_stage'),
          title: '我的钱包与官方模型',
          subtitle: '透明按量计费 · KV-Cache 静态前缀命中折扣 · 兑换券即时核销',
          glyph: TavernVectorGlyph.wallet,
          actions: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                side: BorderSide(color: tokens.glassBorder),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: _loadSummary,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text(
                '刷新账单',
                style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w600),
              ),
            ),
          ],
          child: user == null || user.isGuest
              ? _buildGuestNotice(tokens)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 左翼：钱包主卡 + 兑换券核销 + 计费小贴士（平板横屏自适应收窄防挤压右侧）
                      SizedBox(
                        width: isCompactDesktopLayout(context) ? 312 : 372,
                        child: ListView(
                          physics: const BouncingScrollPhysics(),
                          children: [
                            _buildBalanceCard(tokens),
                            const SizedBox(height: 16),
                            _buildRedeemCard(tokens),
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: tokens.accent.withOpacityCompat(
                                  tokens.isDark ? 0.11 : 0.08,
                                ),
                                borderRadius: BorderRadius.circular(15),
                                border: Border.all(
                                  color: tokens.accent.withOpacityCompat(0.24),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.bolt_rounded,
                                        size: 16,
                                        color: tokens.accent,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '当前通道与省费提示',
                                        style: TextStyle(
                                          fontSize: 12.8,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '当前模式：${_channelMode == 'official' ? '官方自带模型（钱包按量计费）' : '自填 API 密钥通道'}\n'
                                    '连续长对话尽量保持静态世界书与人设稳定，可高频触发 KV-Cache 命中折扣，大幅节省 Token 消耗。',
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      height: 1.5,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 22),
                      // 右翼：官方自带模型（宽屏自适应网格）+ 收支与扣费明细
                      Expanded(
                        child: RefreshIndicator(
                          onRefresh: _loadSummary,
                          child: ListView(
                            physics: const BouncingScrollPhysics(
                              parent: AlwaysScrollableScrollPhysics(),
                            ),
                            padding: const EdgeInsets.only(right: 4, bottom: 20),
                            children: [
                              if (_loadError != null)
                                _buildLoadErrorCard(tokens),
                              Text(
                                '官方自带模型（按实际 Token 扣减钱包余额）',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 10),
                              if (_loading)
                                const Center(
                                  child: Padding(
                                    padding: EdgeInsets.all(20),
                                    child: CircularProgressIndicator(),
                                  ),
                                )
                              else if (_loadError != null &&
                                  _officialModels.isEmpty)
                                const SizedBox.shrink()
                              else if (_officialModels.isEmpty)
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceElevated,
                                    borderRadius: BorderRadius.circular(14),
                                    border:
                                        Border.all(color: tokens.glassBorder),
                                  ),
                                  child: Text(
                                    '管理员尚未上架官方自带模型，你也可以在「外观与全局设置」中绑定自己的 API Key。',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                )
                              else
                                LayoutBuilder(
                                  builder: (ctx, c) {
                                    final twoCols = c.maxWidth >= 660;
                                    if (!twoCols) {
                                      return Column(
                                        children: [
                                          for (final m in _officialModels)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 10,
                                              ),
                                              child: _buildOfficialModelTile(
                                                tokens,
                                                m,
                                              ),
                                            ),
                                        ],
                                      );
                                    }
                                    final cardW = (c.maxWidth - 12) / 2;
                                    return Wrap(
                                      spacing: 12,
                                      runSpacing: 12,
                                      children: [
                                        for (final m in _officialModels)
                                          SizedBox(
                                            width: cardW,
                                            child: _buildOfficialModelTile(
                                              tokens,
                                              m,
                                            ),
                                          ),
                                      ],
                                    );
                                  },
                                ),
                              const SizedBox(height: 20),
                              Text(
                                '收支与调用扣费明细 (${_visibleTransactions.length}/${_transactions.length})',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 8),
                              _buildTransactionFilterBar(tokens),
                              const SizedBox(height: 10),
                              if (_visibleTransactions.isEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 28,
                                    horizontal: 16,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceElevated,
                                    borderRadius: BorderRadius.circular(14),
                                    border:
                                        Border.all(color: tokens.glassBorder),
                                  ),
                                  child: Center(
                                    child: Text(
                                      _transactions.isEmpty
                                          ? '暂无钱包流水记录'
                                          : '当前筛选条件下暂无流水记录',
                                      style: TextStyle(
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ),
                                )
                              else
                                ..._visibleTransactions.map(
                                  (tx) => _buildTransactionTile(tokens, tx),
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

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
          onPressed: () => Navigator.maybePop(context),
        ),
        title: const Text('我的钱包与官方模型'),
        actions: [
          IconButton(
            tooltip: '刷新账单',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadSummary,
          ),
        ],
      ),
      body: TavernTabletContentConstraint(
        maxWidth: 740,
        horizontalPadding: 16,
        child: user == null || user.isGuest
            ? _buildGuestNotice(tokens)
            : RefreshIndicator(
                onRefresh: _loadSummary,
                child: ListView(
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
                  children: [
                    if (_loadError != null) _buildLoadErrorCard(tokens),
                    _buildBalanceCard(tokens),
                    const SizedBox(height: 16),
                    _buildRedeemCard(tokens),
                    const SizedBox(height: 18),
                    Text(
                      '官方自带模型（按实际 Token 扣减钱包余额）',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_loading)
                      const Center(
                        child: Padding(
                          padding: EdgeInsets.all(20),
                          child: CircularProgressIndicator(),
                        ),
                      )
                    else if (_loadError != null && _officialModels.isEmpty)
                      const SizedBox.shrink()
                    else if (_officialModels.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: tokens.surfaceElevated,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Text(
                          '管理员尚未上架官方自带模型，你也可以在「外观与全局设置」中绑定自己的 API Key。',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                      )
                    else
                      ..._officialModels.map(
                        (m) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _buildOfficialModelTile(tokens, m),
                        ),
                      ),
                    const SizedBox(height: 18),
                    Text(
                      '收支与调用扣费明细 (${_visibleTransactions.length}/${_transactions.length})',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _buildTransactionFilterBar(tokens),
                    const SizedBox(height: 8),
                    if (_visibleTransactions.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            _transactions.isEmpty
                                ? '暂无钱包流水记录'
                                : '当前筛选条件下暂无流水记录',
                            style: TextStyle(color: tokens.secondaryText),
                          ),
                        ),
                      )
                    else
                      ..._visibleTransactions.map(
                        (tx) => _buildTransactionTile(tokens, tx),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
