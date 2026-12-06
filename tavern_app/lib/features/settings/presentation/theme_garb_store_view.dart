import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';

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
