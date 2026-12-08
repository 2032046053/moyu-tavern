import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/domain/portrait_media.dart';
import 'custom_background_sheet.dart';

/// B站个性装扮风：全方位二次元主题装扮屋
/// 每套主题同步特化：首页插画横幅、背景色纹、头像框挂件、粉丝编号铭牌与全局气泡配色
class ThemeGarbStoreView extends ConsumerStatefulWidget {
  const ThemeGarbStoreView({super.key});

  @override
  ConsumerState<ThemeGarbStoreView> createState() => _ThemeGarbStoreViewState();
}

class _ThemeGarbStoreViewState extends ConsumerState<ThemeGarbStoreView> {
  String? _manualCategory; // 用户手动切换的分类覆盖；null 表示自动跟随账号性别隔开展示

  @override
  Widget build(BuildContext context) {
    final activeTokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final user = ref.watch(authControllerProvider).user;
    final gender = user?.gender ?? '';

    // 按账号性别自动隔离默认展示：女生默认只看心动男神，男生默认只看二次元少女/经典
    final defaultCategory = gender == 'female'
        ? 'husband'
        : (gender == 'male' ? 'girl' : 'all');
    final activeCategory = _manualCategory ?? defaultCategory;

    final filteredPresets = TavernThemePreset.values.where((preset) {
      if (activeCategory == 'husband') return preset.isHusbandTheme;
      if (activeCategory == 'girl') return !preset.isHusbandTheme;
      return true;
    }).toList();

    final husbandCount =
        TavernThemePreset.values.where((p) => p.isHusbandTheme).length;
    final girlCount = TavernThemePreset.values.length - husbandCount;
    final totalCount = TavernThemePreset.values.length;
    final categoryItems = gender == 'female'
        ? [
            (key: 'husband', label: '心动男神 ($husbandCount)'),
            (key: 'all', label: '全部装扮 ($totalCount)'),
          ]
        : gender == 'male'
            ? [
                (key: 'girl', label: '少女/经典 ($girlCount)'),
                (key: 'all', label: '全部装扮 ($totalCount)'),
              ]
            : [
                (key: 'all', label: '全部 ($totalCount)'),
                (key: 'husband', label: '心动男神 ($husbandCount)'),
                (key: 'girl', label: '少女/经典 ($girlCount)'),
              ];

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 28),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Icon(
                Icons.style_rounded,
                size: 16,
                color: activeTokens.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  gender == 'female'
                      ? '已为你专属甄选「心动男神」装扮系列'
                      : gender == 'male'
                          ? '已为你专属甄选「少女 / 经典」装扮系列'
                          : '二次元特化装扮 · 全站背景与气泡联动换肤',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: activeTokens.secondaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        // 自定义背景快捷入口卡片（单行三列：首页背景、侧边头图、聊天背景，全格式动态支持）
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _CustomBackgroundBannerCard(
            prefs: prefs,
            onTapHome: () => showCustomBackgroundSheet(
              context,
              initialScope: CustomBackgroundScope.home,
            ),
            onTapDrawer: () => showCustomBackgroundSheet(
              context,
              initialScope: CustomBackgroundScope.drawerBanner,
            ),
            onTapChat: () => showCustomBackgroundSheet(
              context,
              initialScope: CustomBackgroundScope.globalChat,
            ),
          ),
        ),
        // 单行紧凑分类筛选胶囊（与酒馆书架筛选栏风格统一，避免换行占用过多纵向空间）
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: SingleChildScrollView(
            key: const Key('theme_category_filter_bar'),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                for (var i = 0; i < categoryItems.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  _GarbCategoryPill(
                    label: categoryItems[i].label,
                    selected: activeCategory == categoryItems[i].key,
                    accent: activeTokens.accent,
                    surfaceGlass: activeTokens.surfaceGlass,
                    glassBorder: activeTokens.glassBorder,
                    primaryText: activeTokens.primaryText,
                    onTap: () => setState(
                      () => _manualCategory = categoryItems[i].key,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        ...filteredPresets.map((preset) {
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
                // 皮肤专属动态粒子氛围特效预览
                ThemeAmbientOverlay(
                  effectType: preset.ambientEffect,
                  primaryColor: previewTokens.accent,
                  secondaryColor: previewTokens.secondaryAccent,
                  particleCount: 10,
                  isDark: true,
                ),
                // 右上角动态立绘标记 + 专属特效徽标胶囊
                Positioned(
                  top: 10,
                  right: 10,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (PortraitMediaTypeExt.inferFromUrl(preset.bannerAsset)
                          .isDynamic) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7.5,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: previewTokens.accent.withOpacityCompat(0.88),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text(
                            '动态 WebP',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacityCompat(0.46),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withOpacityCompat(0.24),
                            width: 0.7,
                          ),
                        ),
                        child: Text(
                          preset.effectBadgeLabel,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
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
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerRight,
                                      child: GarbSerialBadge(
                                        preset: preset,
                                        mini: true,
                                      ),
                                    ),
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

class _GarbCategoryPill extends StatelessWidget {
  const _GarbCategoryPill({
    required this.label,
    required this.selected,
    required this.accent,
    required this.surfaceGlass,
    required this.glassBorder,
    required this.primaryText,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final Color surfaceGlass;
  final Color glassBorder;
  final Color primaryText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        constraints: const BoxConstraints(minHeight: 30),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? accent : surfaceGlass,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? accent : glassBorder,
            width: 0.9,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontSize: 12,
            height: 1.15,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? Colors.white : primaryText,
          ),
        ),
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
    required this.onTapDrawer,
    required this.onTapChat,
  });

  final UiPreferences prefs;
  final VoidCallback onTapHome;
  final VoidCallback onTapDrawer;
  final VoidCallback onTapChat;

  static String _describeUrl(String? rawUrl, String emptyFallback) {
    final clean = rawUrl?.trim() ?? '';
    if (clean.isEmpty) return emptyFallback;
    final type = PortraitMediaTypeExt.inferFromUrl(clean);
    if (!type.isDynamic) return '已自定义';
    final fmt = PortraitMediaTypeExt.inferFormatFromUrl(clean);
    return type.labelFor(format: fmt);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: prefs.hasAnyCustomBackground
              ? tokens.accent.withOpacityCompat(0.5)
              : tokens.glassBorder,
          width: prefs.hasAnyCustomBackground ? 1.2 : 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.05),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.wallpaper_rounded,
                  size: 16,
                  color: tokens.accent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自定义专属背景',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '支持 WebP / GIF / MP4 / Live2D 与静态插画',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.8,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _BgEntryTile(
                  label: '首页背景',
                  subtitle: _describeUrl(prefs.customHomeBackgroundUrl, '跟随主题'),
                  imageUrl: prefs.customHomeBackgroundUrl,
                  metaMap: prefs.backgroundMetaByKey['home'],
                  accent: tokens.accent,
                  onTap: onTapHome,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _BgEntryTile(
                  label: '侧边头图',
                  subtitle: _describeUrl(prefs.customDrawerBannerUrl, '跟随主题'),
                  imageUrl: prefs.customDrawerBannerUrl,
                  metaMap: prefs.backgroundMetaByKey['drawer'],
                  accent: tokens.accent,
                  onTap: onTapDrawer,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _BgEntryTile(
                  label: '聊天背景',
                  subtitle: _describeUrl(prefs.customChatBackgroundUrl, '跟随立绘'),
                  imageUrl: prefs.customChatBackgroundUrl,
                  metaMap: prefs.backgroundMetaByKey['chat'],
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
    this.metaMap,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final String? imageUrl;
  final Map<String, dynamic>? metaMap;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanUrl = imageUrl?.trim() ?? '';
    final hasImg = cleanUrl.isNotEmpty;
    final mediaType = hasImg
        ? PortraitMediaTypeExt.inferFromUrl(cleanUrl)
        : PortraitMediaType.image;
    final meta = PortraitMediaMeta.fromJson(metaMap);
    final thumbUrl = hasImg
        ? meta.resolvePosterOrImageUrl(cleanUrl, mediaType)
        : null;

    Widget buildThumb() {
      if (!hasImg) {
        return Container(
          color: accent.withOpacityCompat(0.12),
          child: Icon(
            Icons.add_photo_alternate_outlined,
            size: 16,
            color: accent,
          ),
        );
      }
      if (thumbUrl != null && thumbUrl.isNotEmpty) {
        return TavernPortraitImage(
          source: thumbUrl,
          enableVideo: false,
          enableLive2d: false,
          alignment: Alignment.center,
        );
      }
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              accent.withOpacityCompat(0.82),
              accent.withOpacityCompat(0.45),
            ],
          ),
        ),
        alignment: Alignment.center,
        child: Icon(
          mediaType == PortraitMediaType.live2d
              ? Icons.auto_awesome_motion_rounded
              : Icons.play_circle_fill_rounded,
          size: 16,
          color: Colors.white,
        ),
      );
    }

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: tokens.surfaceGlass,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: hasImg ? accent.withOpacityCompat(0.45) : tokens.glassBorder,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 28,
                height: 28,
                child: buildThumb(),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              subtitle,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                color: hasImg ? accent : tokens.secondaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
