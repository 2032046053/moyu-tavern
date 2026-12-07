import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import 'custom_background_sheet.dart';

/// B站个性装扮风：全方位二次元主题装扮屋
/// 每套主题同步特化：首页插画横幅、背景色纹、头像框挂件、粉丝编号铭牌与全局气泡配色
class ThemeGarbStoreView extends ConsumerWidget {
  const ThemeGarbStoreView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeTokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final user = ref.watch(authControllerProvider).user;

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 28),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Icon(
                Icons.style_rounded,
                size: 18,
                color: activeTokens.accent,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '选择二次元特化装扮（全站背景、挂件与气泡联动换肤）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: activeTokens.secondaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        // 自定义背景快捷入口卡片（支持自定义首页背景与全局聊天室背景）
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _CustomBackgroundBannerCard(
            prefs: prefs,
            onTapHome: () => showCustomBackgroundSheet(
              context,
              initialScope: CustomBackgroundScope.home,
            ),
            onTapChat: () => showCustomBackgroundSheet(
              context,
              initialScope: CustomBackgroundScope.globalChat,
            ),
          ),
        ),
        ...TavernThemePreset.values.map((preset) {
          final isEquipped = prefs.preset == preset;
          final previewTokens = tokensForPreset(preset);
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: _GarbSkinCard(
              preset: preset,
              previewTokens: previewTokens,
              userAvatar: user?.avatarUrl,
              userNickname: user?.nickname ?? '旅人',
              isEquipped: isEquipped,
              blur: prefs.glassBlur,
              onEquip: () {
                ref.read(uiPreferencesProvider.notifier).setPreset(preset);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('已换上「${preset.fullTitle}」(${preset.serialCode})'),
                    duration: const Duration(seconds: 1),
                  ),
                );
              },
            ),
          );
        }),
      ],
    );
  }
}

class _GarbSkinCard extends StatelessWidget {
  const _GarbSkinCard({
    required this.preset,
    required this.previewTokens,
    required this.userAvatar,
    required this.userNickname,
    required this.isEquipped,
    required this.blur,
    required this.onEquip,
  });

  final TavernThemePreset preset;
  final TavernThemeTokens previewTokens;
  final String? userAvatar;
  final String userNickname;
  final bool isEquipped;
  final double blur;
  final VoidCallback onEquip;

  @override
  Widget build(BuildContext context) {
    final currentTokens = context.tavernTokens;

    return Container(
      decoration: BoxDecoration(
        color: currentTokens.surfaceElevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isEquipped ? previewTokens.accent : currentTokens.glassBorder,
          width: isEquipped ? 1.5 : 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: (isEquipped ? previewTokens.accent : Colors.black)
                .withOpacityCompat(isEquipped ? 0.16 : 0.06),
            blurRadius: 20,
            spreadRadius: -2,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. 顶部装扮头图预览（加高至 162px 完整展示上半身立绘 + 底部标题与右下角铭牌）
          SizedBox(
            height: 162,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (previewTokens.hasHomeHeroBanner)
                  TavernPortraitImage(
                    source: preset.bannerAsset,
                    alignment: const Alignment(0, -0.58),
                  )
                else
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          previewTokens.scaffoldBg,
                          previewTokens.surfaceElevated,
                        ],
                      ),
                    ),
                  ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.48, 0.78, 1.0],
                      colors: [
                        Colors.transparent,
                        Colors.transparent,
                        Colors.black.withOpacityCompat(0.54),
                        Colors.black.withOpacityCompat(0.82),
                      ],
                    ),
                  ),
                ),
                // 底部区域：左侧头像 + 右侧「上行小号白字标题 / 下行色板圆点与右下角编号胶囊」，完全不挡上方立绘人脸
                Positioned(
                  left: 14,
                  right: 12,
                  bottom: 9,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      TavernUserAvatar(
                        source: userAvatar,
                        fallbackText: userNickname,
                        accentColor: previewTokens.accent,
                        radius: 20,
                        frameStyle: preset.frameStyle,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              preset.fullTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                shadows: [
                                  Shadow(
                                    blurRadius: 6,
                                    color: Color(0xCC000000),
                                    offset: Offset(0, 1),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 5),
                            Row(
                              children: [
                                _ColorDot(color: previewTokens.scaffoldBg),
                                const SizedBox(width: 5),
                                _ColorDot(color: previewTokens.accent),
                                const SizedBox(width: 5),
                                _ColorDot(color: previewTokens.secondaryAccent),
                                const Spacer(),
                                Flexible(
                                  flex: 0,
                                  child: GarbSerialBadge(
                                    preset: preset,
                                    mini: true,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // 2. 底部介绍与立即换装按钮
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    preset.subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: currentTokens.secondaryText,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  height: 34,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: previewTokens.accent,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor:
                          previewTokens.accent.withOpacityCompat(0.18),
                      disabledForegroundColor: previewTokens.accent,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    onPressed: isEquipped ? null : onEquip,
                    child: Text(
                      isEquipped ? '装扮中 ✓' : '立即换装',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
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
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 11,
      height: 11,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Colors.white70, width: 1),
      ),
    );
  }
}

class _CustomBackgroundBannerCard extends StatelessWidget {
  const _CustomBackgroundBannerCard({
    required this.prefs,
    required this.onTapHome,
    required this.onTapChat,
  });

  final UiPreferences prefs;
  final VoidCallback onTapHome;
  final VoidCallback onTapChat;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final hasHome = prefs.customHomeBackgroundUrl?.trim().isNotEmpty ?? false;
    final hasChat = prefs.customChatBackgroundUrl?.trim().isNotEmpty ?? false;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: prefs.hasAnyCustomBackground
              ? tokens.accent.withOpacityCompat(0.5)
              : tokens.glassBorder,
          width: prefs.hasAnyCustomBackground ? 1.2 : 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.06),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  Icons.wallpaper_rounded,
                  size: 19,
                  color: tokens.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自定义专属背景',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '上传相册壁纸、粘贴图片链接或选用内置高清插画',
                      style: TextStyle(
                        fontSize: 11.5,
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
              Expanded(
                child: _BgEntryTile(
                  label: '首页背景',
                  subtitle: hasHome ? '已自定义' : '跟随主题',
                  imageUrl: prefs.customHomeBackgroundUrl,
                  accent: tokens.accent,
                  onTap: onTapHome,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _BgEntryTile(
                  label: '聊天室背景',
                  subtitle: hasChat ? '已自定义' : '跟随角色立绘',
                  imageUrl: prefs.customChatBackgroundUrl,
                  accent: tokens.accent,
                  onTap: onTapChat,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BgEntryTile extends StatelessWidget {
  const _BgEntryTile({
    required this.label,
    required this.subtitle,
    required this.imageUrl,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final String? imageUrl;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final hasImg = imageUrl != null && imageUrl!.trim().isNotEmpty;

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        height: 62,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: tokens.surfaceGlass,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: hasImg ? accent.withOpacityCompat(0.45) : tokens.glassBorder,
          ),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: SizedBox(
                width: 42,
                height: 42,
                child: hasImg
                    ? TavernPortraitImage(
                        source: imageUrl,
                        alignment: Alignment.center,
                      )
                    : Container(
                        color: accent.withOpacityCompat(0.12),
                        child: Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 19,
                          color: accent,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.8,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: hasImg ? accent : tokens.secondaryText,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
