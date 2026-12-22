import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../chat/presentation/widgets/stage_micro_fx.dart';

class _FunHubEntry {
  const _FunHubEntry({
    required this.keyName,
    required this.emoji,
    required this.title,
    required this.subtitle,
    required this.tag,
    required this.route,
    required this.accent,
  });

  final String keyName;
  final String emoji;
  final String title;
  final String subtitle;
  final String tag;
  final String route;
  final Color accent;
}

/// 墨屿游乐厅 · 沉浸创新玩法聚合大厅（路由 `/fun-hub`）
/// 一屏聚合全部趣味娱乐与情感仪式感新玩法，不挤占主导航栏又 1 秒直达。
class FunHubScreen extends StatelessWidget {
  const FunHubScreen({super.key});

  static const List<_FunHubEntry> _entries = [
    _FunHubEntry(
      keyName: 'fun_hub_mini_games',
      emoji: '🃏',
      title: '酒馆微醺小游戏厅',
      subtitle: '三档尺度真心话大冒险 · 心有灵犀默契考验 · 22 大阿卡纳角色塔罗占卜',
      tag: '人气互动',
      route: '/mini-games',
      accent: Color(0xFFEC4899),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_arena',
      emoji: '🎬',
      title: '跨次元吃瓜小剧场',
      subtitle: '任选书架 2~3 位角色同台修罗场/辩论/吐槽，发弹幕拱火并颁发偏爱 MVP',
      tag: '爆笑整活',
      route: '/arena',
      accent: Color(0xFFF59E0B),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_letters',
      emoji: '💌',
      title: '墨屿慢递信箱',
      subtitle: '4 款精装信纸手写长信 · 火漆印章拆封仪式 · 随信附赠纪念信物陈列柜',
      tag: '浪漫仪式',
      route: '/letters',
      accent: Color(0xFFFB7185),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_memories',
      emoji: '📸',
      title: '羁绊纪念册 & 成就墙',
      subtitle: '自动点亮全站 10 枚羁绊勋章 · 定格角色手写批注心动拍立得相册',
      tag: '长期珍藏',
      route: '/memories',
      accent: Color(0xFFA855F7),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_focus',
      emoji: '⏱️',
      title: '伴侣番茄自习室',
      subtitle: '全屏高清立绘陪读/陪加班 · 雨夜炉火海浪氛围 · 摸鱼戳一下实时监督',
      tag: '自律陪伴',
      route: '/focus',
      accent: Color(0xFF10B981),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_moments',
      emoji: '✨',
      title: '墨屿朋友圈',
      subtitle: '角色结合剧情记忆发日常动态 · 点赞评论回复 · 好友串门吃醋修罗场',
      tag: '日常社交',
      route: '/moments',
      accent: Color(0xFF38BDF8),
    ),
    _FunHubEntry(
      keyName: 'fun_hub_mystery',
      emoji: '🕵️',
      title: '单人 AI 剧本杀剧场',
      subtitle: '3 套官方推理本 + 自选角色卡组局 · 大厅对质 · 小黑屋 1v1 私聊搜证',
      tag: '烧脑推理',
      route: '/mystery',
      accent: Color(0xFF8B5CF6),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final width = MediaQuery.sizeOf(context).width;
    final isCompact = width < 540;

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        backgroundColor: tokens.surfaceGlass.withValues(alpha: 0.85),
        elevation: 0,
        leading: IconButton(
          tooltip: '返回',
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: tokens.primaryText),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          '墨屿游乐厅 · 玩法中心',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              isCompact ? 12 : 22,
              14,
              isCompact ? 12 : 22,
              28,
            ),
            children: [
              const RealtimeEasterEggSlot(),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      tokens.accent
                          .withValues(alpha: tokens.isDark ? 0.28 : 0.14),
                      tokens.secondaryAccent
                          .withValues(alpha: tokens.isDark ? 0.22 : 0.10),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: tokens.accent.withValues(alpha: 0.38),
                  ),
                ),
                child: Row(
                  children: [
                    const Text('🎮', style: TextStyle(fontSize: 30)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '墨屿沉浸玩法大厅（7 大特色互动）',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '不只是文字对话：和喜欢的角色玩微醺小游戏、看跨次元修罗场、写火漆手写信、集拍立得与一起自律自习！',
                            style: TextStyle(
                              fontSize: 12.4,
                              color: tokens.secondaryText,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cols = constraints.maxWidth >= 680 ? 2 : 1;
                  final cardWidth = cols == 2
                      ? (constraints.maxWidth - 14) / 2
                      : constraints.maxWidth;
                  return Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      for (final item in _entries)
                        SizedBox(
                          width: cardWidth,
                          child: Material(
                            color: tokens.surfaceGlass.withValues(alpha: 0.8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: BorderSide(
                                color: item.accent.withValues(alpha: 0.38),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: Key(item.keyName),
                              onTap: () => context.push(item.route),
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: item.accent.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        item.emoji,
                                        style: const TextStyle(fontSize: 24),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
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
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: item.accent
                                                      .withValues(alpha: 0.16),
                                                  borderRadius:
                                                      BorderRadius.circular(999),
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
                                          const SizedBox(height: 5),
                                          Text(
                                            item.subtitle,
                                            style: TextStyle(
                                              fontSize: 12.3,
                                              height: 1.48,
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
                        ),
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
