import 'package:flutter/material.dart';
import '../../core/theme/tavern_theme.dart';
import '../../features/characters/domain/character.dart';
import 'tavern_portrait_image.dart';

/// 全屏角色立绘氛围底衬组件
/// - 在「立绘毛玻璃」风格下：展示高清二次元角色立绘 + 上下柔化渐变压暗遮罩，保证前景文字清晰易读
/// - 在「深空暗夜 / 暖纸书卷」风格下：平滑切换为纯粹单色阅读底色
class PortraitBackdrop extends StatelessWidget {
  const PortraitBackdrop({
    super.key,
    required this.character,
    required this.dimOpacity,
    required this.child,
  });

  final CharacterCardModel character;
  final double dimOpacity;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    if (!tokens.usePortraitBackdrop) {
      return ColoredBox(
        color: tokens.scaffoldBg,
        child: child,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 全屏高清角色立绘（内置 assets 或自定义网络立绘）
        TavernPortraitImage(
          source: character.portraitAssetOrUrl ??
              TavernPortraitImage.seraphinaPortrait,
          alignment: const Alignment(0, -0.30),
          fallbackColors: character.themeColors,
        ),

        // 2. 柔化渐变压暗遮罩（可在设置与右侧抽屉实时调节透明度）
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.32, 0.72, 1.0],
                colors: [
                  Colors.black
                      .withOpacityCompat((dimOpacity + 0.10).clamp(0.0, 0.92)),
                  Colors.black
                      .withOpacityCompat((dimOpacity * 0.72).clamp(0.0, 0.85)),
                  Colors.black
                      .withOpacityCompat((dimOpacity + 0.12).clamp(0.0, 0.92)),
                  Colors.black
                      .withOpacityCompat((dimOpacity + 0.28).clamp(0.0, 0.96)),
                ],
              ),
            ),
          ),
        ),

        // 3. 页面前景内容
        child,
      ],
    );
  }
}
