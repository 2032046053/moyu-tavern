import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../chat/presentation/widgets/stage_micro_fx.dart';

class _FunHubEntry {
  const _FunHubEntry({
    required this.keyName,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.tag,
    required this.route,
    required this.accent,
    this.isFlagship = false,
  });

  final String keyName;
  final IconData icon;
  final String title;
  final String subtitle;
  final String tag;
  final String route;
  final Color accent;
  final bool isFlagship;
}

/// 墨屿游乐厅 · 沉浸创新玩法聚合大厅（路由 `/fun-hub`）
/// 统一接入全站高定 2K 壁纸 + 双角极光琉璃舞台，采用 2×3 均衡画廊 + 底部全宽旗舰剧本杀横幅排布。
class FunHubScreen extends StatelessWidget {
  const FunHubScreen({super.key});

  static const List<_FunHubEntry> _gridEntries = [
    _FunHubEntry(
      keyName: 'fun_hub_mini_games',
      icon: Icons.style_rounded,
      title: '酒馆微醺小游戏厅',
      subtitle: '三档真心话大冒险、心有灵犀默契考验与 22 大阿卡纳角色塔罗占卜',
      tag: '人气互动',
      route: '/mini-games',
      accent: Color(0xFFEC4899),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_arena',
      icon: Icons.theater_comedy_rounded,
      title: '跨次元吃瓜小剧场',
      subtitle: '任选 2~3 位角色同台修罗场辩论吐槽，发弹幕拱火并颁发偏爱 MVP',
      tag: '爆笑整活',
      route: '/arena',
      accent: Color(0xFFF59E0B),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_letters',
      icon: Icons.mark_email_read_rounded,
      title: '墨屿慢递信箱',
      subtitle: '4 款精装信纸手写长信、火漆印章拆封仪式与随信纪念信物陈列柜',
      tag: '浪漫仪式',
      route: '/letters',
      accent: Color(0xFFFB7185),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_memories',
      icon: Icons.photo_camera_rounded,
      title: '羁绊纪念册 & 成就墙',
      subtitle: '自动点亮全站 10 枚羁绊勋章，定格角色手写批注的心动拍立得相册',
      tag: '长期珍藏',
      route: '/memories',
      accent: Color(0xFFA855F7),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_focus',
      icon: Icons.timer_rounded,
      title: '伴侣番茄自习室',
      subtitle: '全屏高清立绘陪读陪加班，雨夜炉火白噪音氛围与摸鱼戳一下监督',
      tag: '自律陪伴',
      route: '/focus',
      accent: Color(0xFF10B981),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_moments',
      icon: Icons.auto_awesome_rounded,
      title: '墨屿朋友圈',
      subtitle: '角色结合剧情记忆发日常动态，点赞评论互动与好友串门吃醋修罗场',
      tag: '日常社交',
      route: '/moments',
      accent: Color(0xFF38BDF8),
    ),
  ];

  static const _FunHubEntry _flagshipEntry = _FunHubEntry(
    keyName: 'fun_hub_mystery',
    icon: Icons.policy_rounded,
    title: '单人 AI 剧本杀剧场',
    subtitle: '3 套官方悬疑推理本 + 自由挑选书架角色卡组局，大厅公开对质、小黑屋 1v1 私聊搜证并亲手指认凶手结案',
    tag: '烧脑推理 · 旗舰推荐',
    route: '/mystery',
    accent: Color(0xFF8B5CF6),
    isFlagship: true,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final width = MediaQuery.sizeOf(context).width;
    final isCompact = width < 560;

    return TavernSecondaryPageScaffold(
      title: '墨屿游乐厅 · 玩法中心',
      subtitle: '7 大沉浸互动玩法 · 角色记忆实时联动，陪伴不止文字对话',
      glyph: TavernVectorGlyph.effectsSpark,
      stageKey: const Key('desktop_fun_hub_stage'),
      desktopMaxWidth: 1120,
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          isCompact ? 12 : 24,
          isCompact ? 14 : 20,
          isCompact ? 12 : 24,
          28,
        ),
        children: [
          const RealtimeEasterEggSlot(),
          _FunHubHeroSpotlight(tokens: tokens, isCompact: isCompact),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 660 ? 2 : 1;
              final cardWidth = cols == 2
                  ? (constraints.maxWidth - 14) / 2
                  : constraints.maxWidth;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      for (final item in _gridEntries)
                        SizedBox(
                          width: cardWidth,
                          child: _FunHubPortalCard(
                            entry: item,
                            tokens: tokens,
                            onTap: () => context.push(item.route),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _FunHubFlagshipBanner(
                    entry: _flagshipEntry,
                    tokens: tokens,
                    wide: constraints.maxWidth >= 600,
                    onTap: () => context.push(_flagshipEntry.route),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _FunHubHeroSpotlight extends StatelessWidget {
  const _FunHubHeroSpotlight({
    required this.tokens,
    required this.isCompact,
  });

  final TavernThemeTokens tokens;
  final bool isCompact;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    tokens.accent.withOpacityCompat(tokens.isDark ? 0.24 : 0.14),
                    tokens.surfaceGlass
                        .withOpacityCompat(tokens.isDark ? 0.62 : 0.85),
                    tokens.secondaryAccent
                        .withOpacityCompat(tokens.isDark ? 0.20 : 0.12),
                  ],
                  stops: const [0.0, 0.55, 1.0],
                ),
              ),
            ),
          ),
          Positioned(
            right: -34,
            top: -38,
            child: IgnorePointer(
              child: Container(
                width: 156,
                height: 156,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      tokens.accent.withOpacityCompat(0.28),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Container(
            padding: EdgeInsets.all(isCompact ? 15 : 20),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: tokens.accent.withOpacityCompat(0.36),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: isCompact ? 46 : 54,
                  height: isCompact ? 46 : 54,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        tokens.accent.withOpacityCompat(0.92),
                        tokens.secondaryAccent.withOpacityCompat(0.86),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: tokens.accent.withOpacityCompat(0.36),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.sports_esports_rounded,
                    size: isCompact ? 24 : 28,
                    color: Colors.white,
                  ),
                ),
                SizedBox(width: isCompact ? 12 : 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '墨屿沉浸玩法大厅（7 大特色互动）',
                        style: TextStyle(
                          fontSize: isCompact ? 15 : 17,
                          fontWeight: FontWeight.w800,
                          color: tokens.primaryText,
                          letterSpacing: 0.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '不只是文字对话：与喜欢的角色玩微醺小游戏、看跨次元修罗场、拆火漆手写信、集心动拍立得或开一局悬疑剧本杀。',
                        style: TextStyle(
                          fontSize: isCompact ? 12 : 12.6,
                          color: tokens.secondaryText,
                          height: 1.48,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 7,
                        runSpacing: 6,
                        children: [
                          _HeroMetaPill(
                            icon: Icons.auto_awesome_rounded,
                            label: '剧情记忆同步',
                            color: tokens.accent,
                            tokens: tokens,
                          ),
                          _HeroMetaPill(
                            icon: Icons.favorite_outline_rounded,
                            label: '好感与勋章联动',
                            color: tokens.secondaryAccent,
                            tokens: tokens,
                          ),
                          _HeroMetaPill(
                            icon: Icons.groups_outlined,
                            label: '支持自选书架角色',
                            color: const Color(0xFF38BDF8),
                            tokens: tokens,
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
    );
  }
}

class _HeroMetaPill extends StatelessWidget {
  const _HeroMetaPill({
    required this.icon,
    required this.label,
    required this.color,
    required this.tokens,
  });

  final IconData icon;
  final String label;
  final Color color;
  final TavernThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacityCompat(tokens.isDark ? 0.16 : 0.11),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withOpacityCompat(0.32)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
        ],
      ),
    );
  }
}

class _FunHubPortalCard extends StatefulWidget {
  const _FunHubPortalCard({
    required this.entry,
    required this.tokens,
    required this.onTap,
  });

  final _FunHubEntry entry;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;

  @override
  State<_FunHubPortalCard> createState() => _FunHubPortalCardState();
}

class _FunHubPortalCardState extends State<_FunHubPortalCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.entry;
    final tokens = widget.tokens;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, _hovered ? -2.0 : 0.0, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              item.accent.withOpacityCompat(
                _hovered
                    ? (tokens.isDark ? 0.18 : 0.12)
                    : (tokens.isDark ? 0.10 : 0.06),
              ),
              tokens.surfaceGlass.withOpacityCompat(
                tokens.isDark ? 0.70 : 0.88,
              ),
            ],
          ),
          border: Border.all(
            color: item.accent.withOpacityCompat(_hovered ? 0.65 : 0.30),
            width: _hovered ? 1.25 : 1.0,
          ),
          boxShadow: [
            if (_hovered)
              BoxShadow(
                color: item.accent.withOpacityCompat(
                  tokens.isDark ? 0.24 : 0.14,
                ),
                blurRadius: 22,
                offset: const Offset(0, 8),
              )
            else
              BoxShadow(
                color: Colors.black.withOpacityCompat(
                  tokens.isDark ? 0.18 : 0.05,
                ),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: Key(item.keyName),
            onTap: widget.onTap,
            splashColor: item.accent.withOpacityCompat(0.16),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          item.accent.withOpacityCompat(0.28),
                          item.accent.withOpacityCompat(0.12),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(15),
                      border: Border.all(
                        color: item.accent.withOpacityCompat(0.42),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      item.icon,
                      size: 24,
                      color: item.accent,
                    ),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: item.accent.withOpacityCompat(
                                  tokens.isDark ? 0.18 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: item.accent.withOpacityCompat(0.32),
                                ),
                              ),
                              child: Text(
                                item.tag,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: item.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.3,
                            height: 1.48,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Text(
                              '进入体验',
                              style: TextStyle(
                                fontSize: 11.4,
                                fontWeight: FontWeight.w700,
                                color: _hovered
                                    ? item.accent
                                    : item.accent.withOpacityCompat(0.82),
                              ),
                            ),
                            const SizedBox(width: 3),
                            AnimatedSlide(
                              duration: const Duration(milliseconds: 160),
                              offset: _hovered
                                  ? const Offset(0.18, 0)
                                  : Offset.zero,
                              child: Icon(
                                Icons.arrow_forward_rounded,
                                size: 13.5,
                                color: item.accent,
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
          ),
        ),
      ),
    );
  }
}

/// 底部全宽旗舰剧本杀横幅卡：彻底消除 7 卡在双列网格下右下角留白的视觉失衡
class _FunHubFlagshipBanner extends StatefulWidget {
  const _FunHubFlagshipBanner({
    required this.entry,
    required this.tokens,
    required this.wide,
    required this.onTap,
  });

  final _FunHubEntry entry;
  final TavernThemeTokens tokens;
  final bool wide;
  final VoidCallback onTap;

  @override
  State<_FunHubFlagshipBanner> createState() => _FunHubFlagshipBannerState();
}

class _FunHubFlagshipBannerState extends State<_FunHubFlagshipBanner> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.entry;
    final tokens = widget.tokens;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, _hovered ? -2.0 : 0.0, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              item.accent.withOpacityCompat(
                _hovered
                    ? (tokens.isDark ? 0.28 : 0.16)
                    : (tokens.isDark ? 0.18 : 0.10),
              ),
              tokens.surfaceGlass.withOpacityCompat(
                tokens.isDark ? 0.72 : 0.90,
              ),
              tokens.accent.withOpacityCompat(
                tokens.isDark ? 0.14 : 0.08,
              ),
            ],
            stops: const [0.0, 0.58, 1.0],
          ),
          border: Border.all(
            color: item.accent.withOpacityCompat(_hovered ? 0.72 : 0.42),
            width: _hovered ? 1.3 : 1.05,
          ),
          boxShadow: [
            BoxShadow(
              color: item.accent.withOpacityCompat(
                _hovered ? 0.28 : (tokens.isDark ? 0.14 : 0.08),
              ),
              blurRadius: _hovered ? 26 : 16,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: Key(item.keyName),
            onTap: widget.onTap,
            splashColor: item.accent.withOpacityCompat(0.18),
            child: Padding(
              padding: EdgeInsets.all(widget.wide ? 18 : 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: widget.wide ? 56 : 48,
                    height: widget.wide ? 56 : 48,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          item.accent,
                          Color.lerp(item.accent, tokens.accent, 0.45)!,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: item.accent.withOpacityCompat(0.36),
                          blurRadius: 16,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      item.icon,
                      size: widget.wide ? 28 : 24,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              item.title,
                              style: TextStyle(
                                fontSize: widget.wide ? 16 : 15,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: item.accent.withOpacityCompat(
                                  tokens.isDark ? 0.24 : 0.14,
                                ),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: item.accent.withOpacityCompat(0.45),
                                ),
                              ),
                              child: Text(
                                item.tag,
                                style: TextStyle(
                                  fontSize: 10.6,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.isDark
                                      ? const Color(0xFFD8B4FE)
                                      : item.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          item.subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.4,
                            height: 1.48,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (widget.wide) ...[
                    const SizedBox(width: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            item.accent,
                            Color.lerp(item.accent, tokens.accent, 0.4)!,
                          ],
                        ),
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: [
                          BoxShadow(
                            color: item.accent.withOpacityCompat(0.32),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '立即开局',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          SizedBox(width: 4),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 14.5,
                            color: Colors.white,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
