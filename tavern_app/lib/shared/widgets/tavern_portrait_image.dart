import 'package:flutter/material.dart';

/// 统一角色立绘与头像图片组件
/// 同时支持内置安装包高清立绘（assets/...）与网络自定义直链（https://...）
class TavernPortraitImage extends StatelessWidget {
  const TavernPortraitImage({
    super.key,
    required this.source,
    this.alignment = const Alignment(0, -0.35),
    this.fit = BoxFit.cover,
    this.fallbackColors = const [
      Color(0xFF1F163D),
      Color(0xFF392363),
      Color(0xFF12182D),
    ],
  });

  final String? source;
  final Alignment alignment;
  final BoxFit fit;
  final List<Color> fallbackColors;

  static const String defaultUserAvatar = 'assets/portraits/default_avatar.jpg';
  static const String seraphinaPortrait = 'assets/portraits/seraphina.jpg';
  static const String kurohaPortrait = 'assets/portraits/kuroha.jpg';
  static const String linwanPortrait = 'assets/portraits/linwan.jpg';
  static const String crimsonPortrait = 'assets/portraits/crimson_umbrella.jpg';

  static const List<({String label, String assetPath})> builtInPortraits = [
    (label: '星渊占星', assetPath: seraphinaPortrait),
    (label: '霓虹雨夜', assetPath: kurohaPortrait),
    (label: '夜雪纸伞', assetPath: linwanPortrait),
    (label: '绯夜暗伞', assetPath: crimsonPortrait),
  ];

  @override
  Widget build(BuildContext context) {
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: fallbackColors,
        ),
      ),
    );

    final path = source?.trim() ?? '';
    if (path.isEmpty) return fallback;

    if (path.startsWith('http://') || path.startsWith('https://')) {
      return Image.network(
        path,
        fit: fit,
        alignment: alignment,
        errorBuilder: (_, __, ___) => fallback,
      );
    }

    return Image.asset(
      path,
      fit: fit,
      alignment: alignment,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}

/// 圆形二次元用户头像组件
class TavernUserAvatar extends StatelessWidget {
  const TavernUserAvatar({
    super.key,
    required this.source,
    required this.fallbackText,
    required this.accentColor,
    this.radius = 21,
    this.borderWidth = 1.6,
  });

  final String? source;
  final String fallbackText;
  final Color accentColor;
  final double radius;
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    final size = radius * 2;
    final path = (source == null || source!.trim().isEmpty)
        ? TavernPortraitImage.defaultUserAvatar
        : source!.trim();

    Widget fallback = Container(
      color: accentColor.withAlpha(64),
      alignment: Alignment.center,
      child: Text(
        fallbackText.characters.first,
        style: TextStyle(
          fontSize: radius * 0.8,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );

    Widget image;
    if (path.startsWith('http://') || path.startsWith('https://')) {
      image = Image.network(
        path,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallback,
      );
    } else {
      image = Image.asset(
        path,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallback,
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withAlpha(110),
          width: borderWidth,
        ),
      ),
      child: ClipOval(child: image),
    );
  }
}
