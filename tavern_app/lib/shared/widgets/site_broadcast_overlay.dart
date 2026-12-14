import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/android_update.dart' show updateNavigatorKey;
import '../../core/network/tavern_api_client.dart';
import '../../features/auth/presentation/auth_controller.dart';

const String _kDismissedBannerIdKey = 'moyu_broadcast_dismissed_banner_id';
const String _kSeenModalIdKey = 'moyu_broadcast_seen_modal_id';

class SiteAnnouncement {
  const SiteAnnouncement({
    required this.active,
    required this.id,
    required this.title,
    required this.content,
    required this.level,
    required this.displayMode,
  });

  final bool active;
  final String id;
  final String title;
  final String content;
  final String level; // info | promo | warning | urgent
  final String displayMode; // banner | modal | both

  factory SiteAnnouncement.fromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return const SiteAnnouncement(
        active: false,
        id: '',
        title: '',
        content: '',
        level: 'info',
        displayMode: 'banner',
      );
    }
    return SiteAnnouncement(
      active: json['active'] == true,
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      level: json['level']?.toString() ?? 'info',
      displayMode: json['displayMode']?.toString() ?? 'banner',
    );
  }
}

class SiteMaintenanceInfo {
  const SiteMaintenanceInfo({
    required this.enabled,
    required this.title,
    required this.message,
    required this.eta,
  });

  final bool enabled;
  final String title;
  final String message;
  final String eta;

  factory SiteMaintenanceInfo.fromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return const SiteMaintenanceInfo(
        enabled: false,
        title: '墨屿酒馆正在修缮升级',
        message: '酒馆正在进行短暂维护升级，请稍候片刻再推门入座。',
        eta: '',
      );
    }
    return SiteMaintenanceInfo(
      enabled: json['enabled'] == true || json['maintenance'] == true,
      title: (json['title']?.toString().trim().isNotEmpty == true)
          ? json['title'].toString().trim()
          : '墨屿酒馆正在修缮升级',
      message: (json['message']?.toString().trim().isNotEmpty == true)
          ? json['message'].toString().trim()
          : ((json['detail']?.toString().trim().isNotEmpty == true)
              ? json['detail'].toString().trim()
              : '酒馆正在进行短暂维护升级，请稍候片刻再推门入座。'),
      eta: json['eta']?.toString().trim() ?? '',
    );
  }
}

/// 全站运营公告横幅 / 首次弹窗 + 酒馆停服维护覆盖层。
class SiteBroadcastObserver extends ConsumerStatefulWidget {
  const SiteBroadcastObserver({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<SiteBroadcastObserver> createState() =>
      _SiteBroadcastObserverState();
}

class _SiteBroadcastObserverState extends ConsumerState<SiteBroadcastObserver> {
  Timer? _bootTimer;
  SiteAnnouncement? _announcement;
  SiteMaintenanceInfo? _maintenance;
  String _dismissedBannerId = '';
  bool _checking = false;
  bool _modalShowing = false;

  @override
  void initState() {
    super.initState();
    TavernApiClient.instance.onMaintenance = (payload) {
      if (!mounted) return;
      setState(() {
        _maintenance = SiteMaintenanceInfo.fromJson(payload);
      });
    };
    _bootTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        _refreshBroadcast();
      }
    });
  }

  @override
  void dispose() {
    _bootTimer?.cancel();
    if (TavernApiClient.instance.onMaintenance != null) {
      TavernApiClient.instance.onMaintenance = null;
    }
    super.dispose();
  }

  Future<void> _refreshBroadcast() async {
    if (_checking || TavernApiClient.instance.planKind != null) return;
    _checking = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final dismissedBanner = prefs.getString(_kDismissedBannerIdKey) ?? '';
      final seenModal = prefs.getString(_kSeenModalIdKey) ?? '';
      final data = await TavernApiClient.instance.fetchSystemBroadcast();
      if (!mounted) return;
      final ann = SiteAnnouncement.fromJson(
        data['announcement'] as Map<String, dynamic>?,
      );
      final maint = SiteMaintenanceInfo.fromJson(
        data['maintenance'] as Map<String, dynamic>?,
      );
      setState(() {
        _dismissedBannerId = dismissedBanner;
        _announcement = ann.active ? ann : null;
        _maintenance = maint.enabled ? maint : null;
      });

      if (ann.active &&
          (ann.displayMode == 'modal' || ann.displayMode == 'both') &&
          ann.id.isNotEmpty &&
          ann.id != seenModal &&
          !_modalShowing) {
        _showAnnouncementModal(ann);
      }
    } catch (_) {
      // 静默忽略网络抖动或离线环境，绝不阻断正常启动
    } finally {
      _checking = false;
    }
  }

  Future<void> _dismissBanner(String id) async {
    setState(() => _dismissedBannerId = id);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kDismissedBannerIdKey, id);
    } catch (_) {}
  }

  void _showAnnouncementModal(SiteAnnouncement ann) {
    final navCtx = updateNavigatorKey.currentState?.overlay?.context ??
        updateNavigatorKey.currentContext;
    if (navCtx == null || !navCtx.mounted) return;
    _modalShowing = true;
    final accent = _accentForLevel(ann.level);
    showDialog<void>(
      context: navCtx,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.campaign_rounded, color: accent, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                ann.title.isEmpty ? '酒馆公告' : ann.title,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: SelectableText(
              ann.content,
              style: const TextStyle(fontSize: 14.5, height: 1.65),
            ),
          ),
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: accent),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('我知道了'),
          ),
        ],
      ),
    ).whenComplete(() async {
      _modalShowing = false;
      if (ann.id.isNotEmpty) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_kSeenModalIdKey, ann.id);
        } catch (_) {}
      }
    });
  }

  Color _accentForLevel(String level) {
    switch (level) {
      case 'promo':
        return const Color(0xFFFB7299);
      case 'warning':
        return const Color(0xFFF59E0B);
      case 'urgent':
        return const Color(0xFFEF4444);
      default:
        return const Color(0xFF3B82F6);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final isAdmin = auth.user?.isAdmin == true;
    final ann = _announcement;
    final showBanner = ann != null &&
        ann.active &&
        (ann.displayMode == 'banner' || ann.displayMode == 'both') &&
        (ann.id.isEmpty || ann.id != _dismissedBannerId);
    final maint = _maintenance;
    final showMaintenance = maint != null && maint.enabled && !isAdmin;

    if (!showBanner && !showMaintenance) {
      return widget.child;
    }

    return Stack(
      children: [
        widget.child,
        if (showBanner && !showMaintenance)
          Positioned(
            top: 8,
            left: 16,
            right: 16,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: _AnnouncementBannerCard(
                    announcement: ann,
                    accent: _accentForLevel(ann.level),
                    onTapDetail: () => _showAnnouncementModal(ann),
                    onDismiss: () => _dismissBanner(ann.id.isEmpty ? ann.title : ann.id),
                  ),
                ),
              ),
            ),
          ),
        if (showMaintenance)
          Positioned.fill(
            child: _MaintenanceBlockerOverlay(
              info: maint,
              onRetry: _refreshBroadcast,
            ),
          ),
      ],
    );
  }
}

class _AnnouncementBannerCard extends StatelessWidget {
  const _AnnouncementBannerCard({
    required this.announcement,
    required this.accent,
    required this.onTapDetail,
    required this.onDismiss,
  });

  final SiteAnnouncement announcement;
  final Color accent;
  final VoidCallback onTapDetail;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Material(
          color: dark
              ? const Color(0xD91A162B)
              : const Color(0xEBFFFFFF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: accent.withValues(alpha: 0.45)),
          ),
          child: InkWell(
            onTap: onTapDetail,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      Icons.campaign_rounded,
                      size: 16,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      announcement.title.isNotEmpty
                          ? (announcement.content.isNotEmpty
                              ? '${announcement.title} · ${announcement.content.replaceAll('\n', ' ')}'
                              : announcement.title)
                          : announcement.content.replaceAll('\n', ' '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: dark ? Colors.white : const Color(0xFF2B213A),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '详情',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: '关闭公告',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    onPressed: onDismiss,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: dark ? Colors.white70 : const Color(0xFF6B5E7A),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MaintenanceBlockerOverlay extends StatelessWidget {
  const _MaintenanceBlockerOverlay({
    required this.info,
    required this.onRetry,
  });

  final SiteMaintenanceInfo info;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xEB151126),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            margin: const EdgeInsets.all(24),
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: const Color(0xFF1F1936),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: const Color(0xFFFB7299).withValues(alpha: 0.45),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.45),
                  blurRadius: 32,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFFFB7299).withValues(alpha: 0.16),
                  ),
                  child: const Center(
                    child: Icon(
                      Icons.auto_fix_high_rounded,
                      size: 32,
                      color: Color(0xFFFB7299),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  info.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  info.message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.65,
                    color: Colors.white.withValues(alpha: 0.85),
                  ),
                ),
                if (info.eta.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFB7299).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      info.eta,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFFFB4CA),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 22),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFFB7299),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 12,
                    ),
                  ),
                  onPressed: onRetry,
                  icon: const Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                  label: const Text('重新检查开放状态'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
