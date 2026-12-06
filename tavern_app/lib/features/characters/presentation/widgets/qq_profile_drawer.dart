import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/change_password_sheet.dart';
import '../../../auth/presentation/user_profile_sheet.dart';
import '../../data/mock_character_repository.dart';

/// B站个性装扮头图 + QQ 左侧个人中心抽屉融合版
class QqProfileSideDrawer extends ConsumerWidget {
  const QqProfileSideDrawer({
    super.key,
    this.onSelectHomeTab,
  });

  final ValueChanged<int>? onSelectHomeTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final user = ref.watch(authControllerProvider).user;
    final tavernCount = ref.watch(characterListProvider).length;

    return Drawer(
      width: MediaQuery.sizeOf(context).width * 0.86,
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        blur: prefs.glassBlur + 8,
        color: tokens.surfaceElevated.withOpacityCompat(0.97),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                tokens.surfaceElevated,
                Color.lerp(
                  tokens.surfaceElevated,
                  tokens.homePatternColors.first,
                  tokens.isDark ? 0.25 : 0.45,
                )!,
              ],
            ),
          ),
          child: Column(
          children: [
            // 1. 顶部 B站风个性装扮横幅头图（加高展示完整上半身立绘 + 底部主题色名片区）
            SizedBox(
              height: 292,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (tokens.hasHomeHeroBanner)
                    TavernPortraitImage(
                      source: prefs.preset.bannerAsset,
                      alignment: const Alignment(0, -0.58),
                    )
                  else
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: tokens.homePatternColors,
                        ),
                      ),
                    ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.56, 0.80, 1.0],
                        colors: [
                          Colors.black.withOpacityCompat(0.22),
                          Colors.transparent,
                          tokens.surfaceElevated.withOpacityCompat(0.76),
                          tokens.surfaceElevated,
                        ],
                      ),
                    ),
                  ),

                  // 顶部状态胶囊 + 关闭按钮
                  SafeArea(
                    bottom: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
                        child: Row(
                          children: [
                            GestureDetector(
                              onTap: () => ref
                                  .read(authControllerProvider.notifier)
                                  .cycleOnlineStatus(),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacityCompat(0.45),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: Colors.white24),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.circle,
                                      size: 7.5,
                                      color: Color(0xFF4ADE80),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      user?.statusText ?? '在线 · 墨屿酒馆',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    Colors.black.withOpacityCompat(0.38),
                              ),
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                              onPressed: () => Navigator.pop(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // 右侧装扮粉丝编号铭牌（紧贴名片上方，不遮挡上半身立绘面部）
                  Positioned(
                    right: 14,
                    bottom: 84,
                    child: GarbSerialBadge(preset: prefs.preset),
                  ),

                  // 底部饱满主题色个人名片卡（清晰展现粉/蓝/青莲等主题色，不再泛白）
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 8,
                    child: GestureDetector(
                      onTap: () {
                        Navigator.pop(context);
                        showUserProfileSheet(context);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: Color.lerp(
                            tokens.surfaceElevated,
                            tokens.accent,
                            tokens.isDark ? 0.16 : 0.14,
                          )!
                              .withOpacityCompat(0.92),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: tokens.accent.withOpacityCompat(0.38),
                            width: 1.0,
                          ),
                        ),
                        child: Row(
                        children: [
                          TavernUserAvatar(
                            source: user?.avatarUrl,
                            fallbackText: user?.nickname ?? '旅',
                            accentColor: tokens.accent,
                            radius: 28,
                            frameStyle: prefs.preset.frameStyle,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        user?.nickname ?? '旅人',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 18.5,
                                          fontWeight: FontWeight.w800,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tokens.accent,
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: const Text(
                                        'LV6',
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    GestureDetector(
                                      onTap: () {
                                        Navigator.pop(context);
                                        ref
                                            .read(
                                                authControllerProvider.notifier)
                                            .logout();
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color: tokens.secondaryText
                                                .withOpacityCompat(0.45),
                                          ),
                                        ),
                                        child: Text(
                                          '切换账号',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  (user?.userPersona.isNotEmpty ?? false)
                                      ? user!.userPersona
                                      : '点击编辑你的 {{user}} 专属旅人人设…',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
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
                  ),
                ],
              ),
            ),

            // 2. 中部功能菜单列表
            Expanded(
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                children: [
                  _DrawerMenuItem(
                    icon: Icons.add_business_rounded,
                    iconColor: const Color(0xFFFB7299),
                    title: '创建专属酒馆',
                    subtitle: '已收录 $tavernCount 座 · 定制角色立绘与开场白',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/create-tavern');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.auto_stories_rounded,
                    iconColor: const Color(0xFF8B5CF6),
                    title: '世界书库',
                    subtitle: '免费领取官方精选角色世界书入库',
                    onTap: () {
                      Navigator.pop(context);
                      if (onSelectHomeTab != null) {
                        onSelectHomeTab!(1);
                      }
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.file_upload_outlined,
                    iconColor: const Color(0xFFEC4899),
                    title: '导入角色卡',
                    subtitle: '支持 Character Card V2 JSON',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/create-tavern?import=1');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.tune_rounded,
                    iconColor: const Color(0xFF10B981),
                    title: '提示词预设中心',
                    subtitle: '编排管道 · 深度注入 · 导入 SillyTavern JSON',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/presets');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.library_books_rounded,
                    iconColor: const Color(0xFF3B82F6),
                    title: '导入世界书',
                    subtitle: '导入 SillyTavern JSON · 静态常驻与动态触发管理',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/import-worldbook');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.account_balance_wallet_rounded,
                    iconColor: const Color(0xFFF59E0B),
                    title: '我的钱包与兑换券',
                    subtitle:
                        '余额 ¥${(user?.walletBalance ?? 0.0).toStringAsFixed(2)} · 官方模型与扣费账单',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/wallet');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.style_outlined,
                    iconColor: const Color(0xFF2EA8FF),
                    title: '个性装扮中心',
                    subtitle: '当前：${prefs.preset.label} (${prefs.preset.serialCode})',
                    onTap: () {
                      Navigator.pop(context);
                      if (onSelectHomeTab != null) {
                        onSelectHomeTab!(2);
                      } else {
                        context.push('/settings');
                      }
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.badge_outlined,
                    iconColor: const Color(0xFFF59E0B),
                    title: '旅人人设名片',
                    subtitle: '修改昵称、头像与 {{user}} 设定',
                    onTap: () {
                      Navigator.pop(context);
                      showUserProfileSheet(context);
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.lock_reset_rounded,
                    iconColor: const Color(0xFF10B981),
                    title: '修改登录密码',
                    subtitle: user?.isGuest == true ? '为游客账号设密' : '账号安全保护',
                    onTap: () {
                      Navigator.pop(context);
                      showChangePasswordSheet(context);
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.tune_rounded,
                    iconColor: const Color(0xFF6366F1),
                    title: '外观与全局设置',
                    subtitle: '字号、毛玻璃强度与压暗遮罩细节微调',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/settings');
                    },
                  ),
                ],
              ),
            ),

            // 3. 底部固定快捷栏（设置 / 一键换装 / 退出）
            SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 12),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: tokens.glassBorder, width: 0.7),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _BottomDrawerAction(
                      icon: Icons.settings_outlined,
                      label: '设置',
                      onTap: () {
                        Navigator.pop(context);
                        context.push('/settings');
                      },
                    ),
                    _BottomDrawerAction(
                      icon: Icons.color_lens_outlined,
                      label: '换装',
                      onTap: () {
                        final values = TavernThemePreset.values;
                        final next = values[
                            (values.indexOf(prefs.preset) + 1) % values.length];
                        ref
                            .read(uiPreferencesProvider.notifier)
                            .setPreset(next);
                      },
                    ),
                    _BottomDrawerAction(
                      icon: Icons.logout_rounded,
                      label: '退出',
                      onTap: () {
                        Navigator.pop(context);
                        ref.read(authControllerProvider.notifier).logout();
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

class _DrawerMenuItem extends StatelessWidget {
  const _DrawerMenuItem({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(15),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconColor.withOpacityCompat(0.15),
                  borderRadius: BorderRadius.circular(11),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 20, color: iconColor),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14.8,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      subtitle,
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
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: tokens.secondaryText.withOpacityCompat(0.75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BottomDrawerAction extends StatelessWidget {
  const _BottomDrawerAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: tokens.primaryText),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: tokens.secondaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
