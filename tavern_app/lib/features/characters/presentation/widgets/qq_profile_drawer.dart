import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/change_password_sheet.dart';
import '../../../auth/presentation/user_profile_sheet.dart';
import '../../data/mock_character_repository.dart';

/// 对标 QQ 左侧个人中心抽屉菜单（二次元毛玻璃定制版）
/// 收纳：用户大名片 + 切换账号 + 创建专属酒馆 + 导入角色卡 + 旅人人设 + 修改密码 + 全局设置 + 底部夜间/退出栏
class QqProfileSideDrawer extends ConsumerWidget {
  const QqProfileSideDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final user = ref.watch(authControllerProvider).user;
    final tavernCount = ref.watch(characterListProvider).length;

    return Drawer(
      width: MediaQuery.sizeOf(context).width * 0.85,
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        blur: prefs.glassBlur + 8,
        color: tokens.surfaceElevated.withOpacityCompat(0.95),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // 1. 顶部状态胶囊与关闭按钮（对标 QQ 抽屉顶栏）
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 14, 6),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: () => ref
                          .read(authControllerProvider.notifier)
                          .cycleOnlineStatus(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.primaryText.withOpacityCompat(0.08),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.circle,
                              size: 8,
                              color: Color(0xFF4ADE80),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              user?.statusText ?? '在线 · 墨屿酒馆',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.primaryText,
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
                            tokens.primaryText.withOpacityCompat(0.08),
                      ),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: tokens.secondaryText,
                      ),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),

              // 2. 中部滚动内容区（个人名片大卡 + 功能菜单列表）
              Expanded(
                child: ListView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  children: [
                    // QQ 风格大号个人名片卡片
                    GestureDetector(
                      onTap: () {
                        Navigator.pop(context);
                        showUserProfileSheet(context);
                      },
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              tokens.accent.withOpacityCompat(
                                tokens.isDark ? 0.22 : 0.14,
                              ),
                              tokens.primaryText.withOpacityCompat(0.04),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: tokens.accent.withOpacityCompat(0.32),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                TavernUserAvatar(
                                  source: user?.avatarUrl,
                                  fallbackText: user?.nickname ?? '旅',
                                  accentColor: tokens.accent,
                                  radius: 30,
                                  borderWidth: 2,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              user?.nickname ?? '旅人',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 19,
                                                fontWeight: FontWeight.w700,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          // 切换账号胶囊（对标 QQ 名字旁切换账号按钮）
                                          GestureDetector(
                                            onTap: () {
                                              Navigator.pop(context);
                                              ref
                                                  .read(authControllerProvider
                                                      .notifier)
                                                  .logout();
                                            },
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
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
                                      const SizedBox(height: 5),
                                      Text(
                                        (user?.userPersona.isNotEmpty ?? false)
                                            ? user!.userPersona
                                            : '点击编辑你的 {{user}} 专属旅人人设…',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          height: 1.35,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            // 徽章与统计栏
                            Row(
                              children: [
                                _MiniBadge(
                                  icon: Icons.auto_awesome_rounded,
                                  text: user?.isGuest == true
                                      ? '过路旅人'
                                      : '墨屿执笔者',
                                  color: const Color(0xFFFBBF24),
                                ),
                                const SizedBox(width: 8),
                                _MiniBadge(
                                  icon: Icons.local_bar_rounded,
                                  text: '已收录酒馆 $tavernCount',
                                  color: tokens.accent,
                                ),
                                const Spacer(),
                                Text(
                                  '编辑资料 >',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: tokens.accent,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 18),

                    // 功能菜单列表（对标 QQ 侧边栏清爽列表风格）
                    _DrawerMenuItem(
                      icon: Icons.add_business_rounded,
                      iconColor: const Color(0xFFA78BFA),
                      title: '创建专属酒馆',
                      subtitle: '定制角色立绘、设定与开场白',
                      onTap: () {
                        Navigator.pop(context);
                        context.push('/create-tavern');
                      },
                    ),
                    _DrawerMenuItem(
                      icon: Icons.file_upload_outlined,
                      iconColor: const Color(0xFFF472B6),
                      title: '导入角色卡',
                      subtitle: '支持 Character Card V2 JSON',
                      onTap: () {
                        Navigator.pop(context);
                        context.push('/create-tavern?import=1');
                      },
                    ),
                    _DrawerMenuItem(
                      icon: Icons.badge_outlined,
                      iconColor: const Color(0xFFFBBF24),
                      title: '旅人人设名片',
                      subtitle: '修改昵称、头像与 {{user}} 设定',
                      onTap: () {
                        Navigator.pop(context);
                        showUserProfileSheet(context);
                      },
                    ),
                    _DrawerMenuItem(
                      icon: Icons.lock_reset_rounded,
                      iconColor: const Color(0xFF60A5FA),
                      title: '修改登录密码',
                      subtitle: user?.isGuest == true ? '为游客账号设密' : '定期更新保护安全',
                      onTap: () {
                        Navigator.pop(context);
                        showChangePasswordSheet(context);
                      },
                    ),
                    _DrawerMenuItem(
                      icon: Icons.palette_outlined,
                      iconColor: const Color(0xFF34D399),
                      title: '外观与全局设置',
                      subtitle: '当前：${prefs.preset.label}',
                      onTap: () {
                        Navigator.pop(context);
                        context.push('/settings');
                      },
                    ),
                  ],
                ),
              ),

              // 3. 底部固定快捷栏（对标 QQ 抽屉左下角：设置 / 风格切换 / 退出）
              Container(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 14),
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
                      icon: prefs.preset == TavernThemePreset.midnight
                          ? Icons.auto_awesome_outlined
                          : Icons.dark_mode_outlined,
                      label: prefs.preset == TavernThemePreset.midnight
                          ? '立绘风'
                          : '夜间',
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
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge({
    required this.icon,
    required this.text,
    required this.color,
  });

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: color.withOpacityCompat(0.16),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: tokens.primaryText,
            ),
          ),
        ],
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
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(15),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconColor.withOpacityCompat(0.16),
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
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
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
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: tokens.primaryText),
            const SizedBox(height: 4),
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
