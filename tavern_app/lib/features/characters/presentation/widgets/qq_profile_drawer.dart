import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/audio/character_tts_service.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/platform/desktop_window_helper.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../../shared/widgets/theme_ambient_effects.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/change_password_sheet.dart';
import '../../../auth/presentation/two_factor_sheet.dart';
import '../../../auth/presentation/user_profile_sheet.dart';
import '../../../settings/presentation/client_download_sheet.dart';
import '../../../settings/presentation/community_contact_sheet.dart';
import '../../../settings/presentation/custom_background_sheet.dart';
import '../../data/mock_character_repository.dart';
import '../../domain/portrait_media.dart';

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
    final voiceState = ref.watch(characterVoiceProvider);
    final tavernCount = ref.watch(characterListProvider).length;
    final communityContact = ref.watch(communityContactProvider).valueOrNull;
    final enabledLlmCount = user?.enabledSavedLlmModels.length ?? 0;
    final enabledTtsCount = voiceState.enabledSavedTtsModels.length;

    return Drawer(
      width: (MediaQuery.sizeOf(context).width * 0.86).clamp(280.0, 392.0),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        enableBlur: false,
        color: tokens.surfaceElevated.withOpacityCompat(0.98),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(tokens.isDark ? 0.42 : 0.16),
            blurRadius: 24,
            offset: const Offset(6, 0),
          ),
        ],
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
            // 1. 顶部无遮挡 B站风个性装扮动态头图（与下方抽屉自然羽化衔接，完整留白展示立绘）
            RepaintBoundary(
              child: SizedBox(
                height: 256,
                child: Stack(
                fit: StackFit.expand,
                children: [
                  if (prefs.customDrawerBannerUrl?.trim().isNotEmpty ?? false)
                    LivingPortraitMotion(
                      enabled: prefs.portraitBreathing &&
                          !PortraitMediaTypeExt.inferFromUrl(
                                  prefs.customDrawerBannerUrl!)
                              .isDynamic,
                      maxScale: 1.03,
                      maxOffsetY: 2.5,
                      child: TavernPortraitImage(
                        source: prefs.customDrawerBannerUrl,
                        portraitMeta: PortraitMediaMeta.fromJson(
                          prefs.backgroundMetaByKey['drawer'],
                        ),
                        enableVideo: isSafeForInlineWebVideo(
                          context,
                          isPrimaryStage: false,
                        ),
                        enableLive2d: isSafeForInlineWebVideo(
                          context,
                          isPrimaryStage: false,
                        ),
                        interactive: false,
                        maxDecodeWidth: recommendedCardDecodeWidth(
                          context,
                          desktopWidth: 1280,
                        ),
                        alignment: const Alignment(0, -0.45),
                      ),
                    )
                  else if (tokens.hasHomeHeroBanner)
                    LivingPortraitMotion(
                      enabled: prefs.portraitBreathing &&
                          !PortraitMediaTypeExt.inferFromUrl(
                                  prefs.preset.drawerBannerAsset)
                              .isDynamic,
                      maxScale: 1.03,
                      maxOffsetY: 2.5,
                      child: TavernPortraitImage(
                        source: prefs.preset.drawerBannerAsset,
                        enableVideo: isSafeForInlineWebVideo(
                          context,
                          isPrimaryStage: false,
                        ),
                        enableLive2d: isSafeForInlineWebVideo(
                          context,
                          isPrimaryStage: false,
                        ),
                        interactive: false,
                        maxDecodeWidth: recommendedCardDecodeWidth(
                          context,
                          desktopWidth: 1280,
                        ),
                        alignment: const Alignment(0, -0.32),
                      ),
                    )
                  else
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: tokens.homePatternColors,
                        ),
                      ),
                    ),
                  // 侧边头图专属氛围粒子微芒
                  if (prefs.preset.ambientEffect !=
                          ThemeAmbientEffectType.none &&
                      prefs.effectLevel != AmbientEffectLevel.minimal)
                    ThemeAmbientOverlay(
                      effectType: prefs.preset.ambientEffect,
                      primaryColor: tokens.accent,
                      secondaryColor: tokens.secondaryAccent,
                      particleCount: 10,
                      isDark: true,
                      level: prefs.effectLevel,
                      enableAtmosphericGlow: false,
                    ),
                  // 仅在最底部做轻柔羽化，让立绘主体充分展示并无缝融入抽屉底色
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.70, 0.90, 1.0],
                          colors: [
                            Colors.black.withOpacityCompat(0.06),
                            Colors.transparent,
                            tokens.surfaceElevated.withOpacityCompat(0.58),
                            tokens.surfaceElevated,
                          ],
                        ),
                      ),
                    ),
                  ),

                  // 顶部左侧快捷更换头图（支持动态/Live2D），右侧关闭按钮，完整留白展示立绘面部
                  SafeArea(
                    bottom: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Row(
                          children: [
                            IconButton(
                              key: const Key('drawer_custom_banner_button'),
                              tooltip: '自定义侧边栏头图（支持动态 / Live2D）',
                              visualDensity: VisualDensity.compact,
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    Colors.black.withOpacityCompat(0.32),
                              ),
                              icon: const Icon(
                                Icons.wallpaper_rounded,
                                size: 17,
                                color: Colors.white,
                              ),
                              onPressed: () {
                                Navigator.pop(context);
                                showCustomBackgroundSheet(
                                  context,
                                  initialScope:
                                      CustomBackgroundScope.drawerBanner,
                                );
                              },
                            ),
                            const Spacer(),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    Colors.black.withOpacityCompat(0.36),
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

                  // 在线状态与装扮编号胶囊贴近头图底缘，不再遮挡人物上半身立绘
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 8,
                    child: Row(
                      children: [
                        Flexible(
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => ref
                                  .read(authControllerProvider.notifier)
                                  .cycleOnlineStatus(),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8.5,
                                  vertical: 3.2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacityCompat(0.42),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: Colors.white.withOpacityCompat(0.30),
                                    width: 0.8,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.circle,
                                      size: 6.5,
                                      color: Color(0xFF4ADE80),
                                    ),
                                    const SizedBox(width: 4.5),
                                    Flexible(
                                      child: Text(
                                        user?.statusText ?? '在线 · 墨屿酒馆',
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.6,
                                          fontWeight: FontWeight.w500,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 172),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: GarbSerialBadge(
                              preset: prefs.preset,
                              mini: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ),

            // 2. 与抽屉底色融为一体的无边框个人信息区（点击编辑旅人人设）
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                Navigator.pop(context);
                showUserProfileSheet(context);
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Row(
                  children: [
                    TavernUserAvatar(
                      source: user?.avatarUrl,
                      fallbackText: user?.nickname ?? '旅',
                      accentColor: tokens.accent,
                      radius: 24,
                      frameStyle: prefs.preset.frameStyle,
                    ),
                    const SizedBox(width: 11),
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
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 17.5,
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
                                    fontSize: 11.0,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 7),
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () {
                                    Navigator.pop(context);
                                    ref
                                        .read(authControllerProvider.notifier)
                                        .logout();
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: tokens.secondaryText
                                            .withOpacityCompat(0.38),
                                      ),
                                    ),
                                    child: Text(
                                      '切换账号',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        fontSize: 11.6,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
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

            Divider(
              height: 1,
              thickness: 0.6,
              indent: 16,
              endIndent: 16,
              color: tokens.glassBorder.withOpacityCompat(0.55),
            ),

            // 3. 中部功能菜单列表
            Expanded(
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
                children: [
                  _DrawerMenuItem(
                    icon: Icons.favorite_rounded,
                    iconColor: const Color(0xFFFB7299),
                    title: '伴侣好友日常',
                    subtitle: '日常短句私聊 · 与酒馆剧情双向共享记忆',
                    onTap: () {
                      Navigator.pop(context);
                      if (onSelectHomeTab != null) {
                        onSelectHomeTab!(3);
                      }
                    },
                  ),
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
                    icon: Icons.sports_esports_rounded,
                    iconColor: const Color(0xFFEC4899),
                    title: '墨屿游乐厅（7 大趣味玩法）',
                    subtitle: '微醺小游戏 · 吃瓜大乱斗 · 慢递信箱 · 拍立得 · 番茄自习室',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/fun-hub');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.auto_awesome_rounded,
                    iconColor: const Color(0xFFFB7299),
                    title: '墨屿朋友圈',
                    subtitle: '角色日常动态 · 好友串门吃醋修罗场',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/moments');
                    },
                  ),
                  _DrawerMenuItem(
                    icon: Icons.travel_explore_rounded,
                    iconColor: const Color(0xFFF59E0B),
                    title: '单人 AI 剧本杀剧场',
                    subtitle: '密室推理 · 小黑屋 1v1 私聊套话 · 搜证结案',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/mystery');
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
                    subtitle: '支持 PNG 角色卡原图与 Character Card V2/V3 JSON',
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
                    icon: Icons.extension_rounded,
                    iconColor: const Color(0xFF8B5CF6),
                    title: '第三方插件与扩展中心',
                    subtitle: '兼容 SillyTavern 扩展包 · 沙盒面板 · 思考档位与规则钩子',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/plugins');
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
                    key: const Key('mobile_drawer_model_hub'),
                    icon: Icons.hub_rounded,
                    iconColor: const Color(0xFFEC4899),
                    title: '模型与语音接口',
                    subtitle: (enabledLlmCount > 0 || enabledTtsCount > 0)
                        ? '已启用 $enabledLlmCount 个对话模型 · $enabledTtsCount 个配音模型'
                        : '配置个人对话 API 与配音大模型 · 多选保存独立开关',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/model-hub');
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
                    icon: Icons.verified_user_rounded,
                    iconColor: user?.twoFactorEnabled == true
                        ? const Color(0xFF10B981)
                        : const Color(0xFF6366F1),
                    title: '双重验证 (2FA)',
                    subtitle: user?.twoFactorEnabled == true
                        ? '已开启 TOTP 动态码保护'
                        : '绑定验证器 APP，防止账号被盗',
                    onTap: () {
                      Navigator.pop(context);
                      showTwoFactorSettingsSheet(context);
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
                    icon: Icons.groups_rounded,
                    iconColor: const Color(0xFF0EA5E9),
                    title: '站长 QQ 与官方 QQ 群',
                    subtitle: communityContact?.drawerSubtitle ??
                        '加官方交流群 · 联系站长反馈建议',
                    onTap: () {
                      Navigator.pop(context);
                      showCommunityContactSheet(context, ref);
                    },
                  ),
                  if (!isWindowsDesktopApp)
                    _DrawerMenuItem(
                      key: const Key('mobile_drawer_download_clients'),
                      icon: Icons.download_rounded,
                      iconColor: const Color(0xFF10B981),
                      title: '下载 Windows / 安卓客户端',
                      subtitle: '电脑桌面原画版 (.exe) · 手机签名 APK 免费直链',
                      onTap: () {
                        Navigator.pop(context);
                        showClientDownloadSheet(context);
                      },
                    ),
                  _DrawerMenuItem(
                    icon: Icons.menu_book_rounded,
                    iconColor: const Color(0xFF06B6D4),
                    title: '新手指南与使用说明书',
                    subtitle: '3 分钟上手 · 角色卡导入 · 省费秘诀与 FAQ',
                    onTap: () {
                      Navigator.pop(context);
                      context.push('/guide');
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
                  color: tokens.surfaceGlass,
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
    super.key,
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
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      iconColor.withOpacityCompat(0.18),
                      iconColor.withOpacityCompat(0.08),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: iconColor.withOpacityCompat(0.22),
                    width: 0.7,
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 19, color: iconColor),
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
                        fontSize: 12.6,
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
                fontSize: 12.6,
                color: tokens.secondaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
