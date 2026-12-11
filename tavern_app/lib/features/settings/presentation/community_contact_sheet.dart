import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/external_link_helper.dart';
import '../../../core/theme/tavern_theme.dart';

/// 站长 QQ 与官方 QQ 群配置数据模型（由管理后台实时下发）
@immutable
class CommunityContactInfo {
  const CommunityContactInfo({
    this.ownerQq = '',
    this.ownerQqName = '墨屿站长',
    this.qqGroupNumber = '',
    this.qqGroupName = '墨屿酒馆官方交流群',
    this.qqGroupJoinUrl = '',
    this.notice = '反馈建议、兑换券咨询或结识同好欢迎加群联系',
  });

  final String ownerQq;
  final String ownerQqName;
  final String qqGroupNumber;
  final String qqGroupName;
  final String qqGroupJoinUrl;
  final String notice;

  bool get hasOwnerQq => ownerQq.trim().isNotEmpty;
  bool get hasQqGroup =>
      qqGroupNumber.trim().isNotEmpty || qqGroupJoinUrl.trim().isNotEmpty;
  bool get hasAny => hasOwnerQq || hasQqGroup;

  String get drawerSubtitle {
    final parts = <String>[];
    if (qqGroupNumber.trim().isNotEmpty) {
      parts.add('QQ群 ${qqGroupNumber.trim()}');
    }
    if (ownerQq.trim().isNotEmpty) {
      parts.add('站长QQ ${ownerQq.trim()}');
    }
    if (parts.isEmpty) {
      return '加官方交流群 · 联系站长反馈建议';
    }
    return parts.join(' · ');
  }

  factory CommunityContactInfo.fromJson(Map<String, dynamic> json) {
    return CommunityContactInfo(
      ownerQq: (json['ownerQq'] ?? '').toString().trim(),
      ownerQqName: (json['ownerQqName'] ?? '墨屿站长').toString().trim().isEmpty
          ? '墨屿站长'
          : (json['ownerQqName'] ?? '墨屿站长').toString().trim(),
      qqGroupNumber: (json['qqGroupNumber'] ?? '').toString().trim(),
      qqGroupName:
          (json['qqGroupName'] ?? '墨屿酒馆官方交流群').toString().trim().isEmpty
              ? '墨屿酒馆官方交流群'
              : (json['qqGroupName'] ?? '墨屿酒馆官方交流群').toString().trim(),
      qqGroupJoinUrl: (json['qqGroupJoinUrl'] ?? '').toString().trim(),
      notice: (json['notice'] ?? '').toString().trim(),
    );
  }
}

/// 实时拉取后端站长 QQ 与官方 QQ 群配置
final communityContactProvider =
    FutureProvider<CommunityContactInfo>((ref) async {
  try {
    final res = await TavernApiClient.instance.getJson('/api/community/contact');
    final raw = res['contact'];
    if (raw is Map<String, dynamic>) {
      return CommunityContactInfo.fromJson(raw);
    }
  } catch (_) {
    // 离线或测试环境静默回退为空配置
  }
  return const CommunityContactInfo();
});

/// 打开「站长 QQ 与官方 QQ 群」弹窗（手机端贴底抽屉，桌面端居中悬浮琉璃卡片）
Future<void> showCommunityContactSheet(
  BuildContext context,
  WidgetRef ref,
) {
  ref.invalidate(communityContactProvider);
  return showTavernAdaptiveModal<void>(
    context: context,
    desktopMaxWidth: 460,
    builder: (_) => const _CommunityContactSheet(),
  );
}

class _CommunityContactSheet extends ConsumerWidget {
  const _CommunityContactSheet();

  Future<void> _copyText(
    BuildContext context, {
    required String value,
    required String successText,
  }) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successText)),
      );
    }
  }

  Future<void> _handleAddOwnerQq(
    BuildContext context,
    CommunityContactInfo info,
  ) async {
    final qq = info.ownerQq.trim();
    if (qq.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: qq));
    final opened = tryOpenExternalUrl(
      'https://wpa.qq.com/msgrd?v=3&uin=${Uri.encodeComponent(qq)}&site=qq&menu=yes',
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            opened
                ? '已复制站长 QQ（$qq），正在为你唤起 QQ…'
                : '已复制站长 QQ 号：$qq，请打开 QQ 搜索添加',
          ),
        ),
      );
    }
  }

  Future<void> _handleJoinQqGroup(
    BuildContext context,
    CommunityContactInfo info,
  ) async {
    final groupNum = info.qqGroupNumber.trim();
    final joinUrl = info.qqGroupJoinUrl.trim();
    if (groupNum.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: groupNum));
    }
    var opened = false;
    if (joinUrl.isNotEmpty) {
      opened = tryOpenExternalUrl(joinUrl);
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            opened
                ? (groupNum.isNotEmpty
                    ? '已复制群号（$groupNum），正在打开一键加群页面…'
                    : '正在打开一键加群页面…')
                : (groupNum.isNotEmpty
                    ? '已复制官方群号：$groupNum，请打开 QQ 搜索群号加入'
                    : '已复制加群链接，请在浏览器或 QQ 中打开'),
          ),
        ),
      );
    }
    if (!opened && groupNum.isEmpty && joinUrl.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: joinUrl));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final asyncContact = ref.watch(communityContactProvider);
    final isDesktop = isTabletOrDesktopLayout(context);

    return Container(
      key: const Key('community_contact_modal_card'),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: isDesktop
            ? BorderRadius.circular(24)
            : const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: isDesktop
              ? tokens.accent.withOpacityCompat(0.32)
              : tokens.glassBorder,
        ),
        boxShadow: isDesktop
            ? [
                BoxShadow(
                  color: Colors.black.withOpacityCompat(
                    tokens.isDark ? 0.42 : 0.14,
                  ),
                  blurRadius: 32,
                  offset: const Offset(0, 14),
                ),
              ]
            : null,
      ),
      child: SafeArea(
        top: false,
        bottom: !isDesktop,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            isDesktop ? 22 : 18,
            isDesktop ? 18 : 14,
            isDesktop ? 22 : 18,
            isDesktop ? 22 : 22,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isDesktop)
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              Row(
                children: [
                  Icon(
                    Icons.groups_rounded,
                    size: 21,
                    color: tokens.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '联系站长 & 官方交流群',
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新最新联系方式',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => ref.invalidate(communityContactProvider),
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 19,
                      color: tokens.secondaryText,
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              asyncContact.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                  ),
                ),
                error: (_, __) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Center(
                    child: Text(
                      '暂未获取到联系方式，请稍后重试',
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                ),
                data: (info) {
                  if (!info.hasAny) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 24,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.surfaceGlass,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: tokens.glassBorder),
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.forum_outlined,
                            size: 32,
                            color: tokens.secondaryText.withOpacityCompat(0.65),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '站长暂未配置 QQ 与官方交流群',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '管理员可在后台「站长与QQ群」随时填写并实时同步至此。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (info.hasQqGroup)
                        _ContactCard(
                          icon: Icons.groups_2_rounded,
                          iconColor: const Color(0xFF3B82F6),
                          badgeText: '官方 QQ 群',
                          title: info.qqGroupName,
                          numberText: info.qqGroupNumber.isNotEmpty
                              ? '群号：${info.qqGroupNumber}'
                              : '点击下方按钮直接加入官方群',
                          primaryLabel: '一键加群',
                          onPrimaryTap: () => _handleJoinQqGroup(context, info),
                          secondaryLabel:
                              info.qqGroupNumber.isNotEmpty ? '复制群号' : null,
                          onSecondaryTap: info.qqGroupNumber.isNotEmpty
                              ? () => _copyText(
                                    context,
                                    value: info.qqGroupNumber,
                                    successText:
                                        '已复制官方群号：${info.qqGroupNumber}',
                                  )
                              : null,
                        ),
                      if (info.hasQqGroup && info.hasOwnerQq)
                        const SizedBox(height: 12),
                      if (info.hasOwnerQq)
                        _ContactCard(
                          icon: Icons.support_agent_rounded,
                          iconColor: const Color(0xFFFB7299),
                          badgeText: '站长 QQ',
                          title: info.ownerQqName,
                          numberText: 'QQ：${info.ownerQq}',
                          primaryLabel: '加站长 QQ',
                          onPrimaryTap: () => _handleAddOwnerQq(context, info),
                          secondaryLabel: '复制 QQ 号',
                          onSecondaryTap: () => _copyText(
                            context,
                            value: info.ownerQq,
                            successText: '已复制站长 QQ：${info.ownerQq}',
                          ),
                        ),
                      if (info.notice.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: tokens.accent.withOpacityCompat(0.09),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: tokens.accent.withOpacityCompat(0.24),
                            ),
                          ),
                          child: Text(
                            info.notice,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContactCard extends StatelessWidget {
  const _ContactCard({
    required this.icon,
    required this.iconColor,
    required this.badgeText,
    required this.title,
    required this.numberText,
    required this.primaryLabel,
    required this.onPrimaryTap,
    this.secondaryLabel,
    this.onSecondaryTap,
  });

  final IconData icon;
  final Color iconColor;
  final String badgeText;
  final String title;
  final String numberText;
  final String primaryLabel;
  final VoidCallback onPrimaryTap;
  final String? secondaryLabel;
  final VoidCallback? onSecondaryTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: iconColor.withOpacityCompat(0.15),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, size: 20, color: iconColor),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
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
                            color: iconColor.withOpacityCompat(0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              fontSize: 11.6,
                              fontWeight: FontWeight.w700,
                              color: iconColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      numberText,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (secondaryLabel != null && onSecondaryTap != null) ...[
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: tokens.primaryText,
                      side: BorderSide(color: tokens.glassBorder),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: onSecondaryTap,
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: Text(
                      secondaryLabel!,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: iconColor,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: onPrimaryTap,
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 15),
                  label: Text(
                    primaryLabel,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
