import 'package:flutter/material.dart';
import '../../core/network/tavern_api_client.dart';
import '../../core/platform/local_subscription_service.dart';

/// 订阅额度悬浮胶囊条。
///
/// 当 Gemini (Antigravity) 订阅通道接入成功后，显示在桌面窗口右下角，
/// 呈现「5 小时剩余」与「周额度剩余」两段百分比信息（实时响应式更新）。
class SubscriptionQuotaPill extends StatelessWidget {
  const SubscriptionQuotaPill({super.key});

  String _formatFraction(dynamic value) {
    final f = double.tryParse(value?.toString() ?? '');
    if (f == null) return '—';
    return '${(f * 100).round()}%';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LocalSubscriptionState>(
      valueListenable: localSubscriptionManager.stateNotifier,
      builder: (context, subState, _) {
        final client = TavernApiClient.instance;
        final activeInApp = subState.isGemini;
        final activeLegacy = client.planKind == 'gemini';
        if (!activeInApp && !activeLegacy) return const SizedBox.shrink();

        final quota = (activeInApp ? subState.quota : client.geminiQuota) ??
            const <String, dynamic>{};
        final fiveH = quota['remaining_5h_fraction'];
        final weekly = quota['remaining_weekly_fraction'];

        return Material(
          type: MaterialType.transparency,
          child: Container(
            key: const Key('subscription_quota_pill'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xEE181A29),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.14),
                width: 0.7,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.24),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.schedule, size: 15, color: Color(0xFF9FB6FF)),
                const SizedBox(width: 6),
                Text(
                  '5 小时剩余 ${_formatFraction(fiveH)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  width: 1,
                  height: 14,
                  color: Colors.white.withValues(alpha: 0.16),
                ),
                const SizedBox(width: 10),
                const Icon(Icons.donut_large, size: 13, color: Color(0xFF8FE3C0)),
                const SizedBox(width: 6),
                Text(
                  '周额度剩余 ${_formatFraction(weekly)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
