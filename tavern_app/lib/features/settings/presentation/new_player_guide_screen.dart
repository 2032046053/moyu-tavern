import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/ios_pwa_install_guide.dart';
import '../../auth/presentation/user_profile_sheet.dart';
import 'custom_background_sheet.dart';

/// 墨屿酒馆内置「新玩家使用说明书 / 新手指南」页面
class NewPlayerGuideScreen extends ConsumerWidget {
  const NewPlayerGuideScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final isDesktop = isDesktopTavernLayout(context);

    final welcomeBanner = Container(
      padding: EdgeInsets.all(isDesktop ? 20 : 18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tokens.accent.withOpacityCompat(tokens.isDark ? 0.28 : 0.16),
            tokens.secondaryAccent
                .withOpacityCompat(tokens.isDark ? 0.22 : 0.12),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: tokens.accent.withOpacityCompat(0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TavernVectorIcon(
                TavernVectorGlyph.hall,
                size: 22,
                color: tokens.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '欢迎来到墨屿酒馆！',
                  style: TextStyle(
                    fontSize: isDesktop ? 18 : 17,
                    fontWeight: FontWeight.w800,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '3 分钟带你玩转角色扮演、PNG/JSON 角色卡导入、多世界书挂载、提示词预设与专属动态背景装扮。点击卡片内按钮可直达对应功能。',
            style: TextStyle(
              fontSize: 12.8,
              height: 1.55,
              color: tokens.secondaryText,
            ),
          ),
        ],
      ),
    );

    final section1 = _GuideSectionCard(
      icon: Icons.rocket_launch_rounded,
      iconColor: const Color(0xFFFB7299),
      title: '一、3 分钟快速开玩',
      blur: prefs.glassBlur,
      children: [
        const _GuideBullet(
          badge: '1',
          title: '编辑旅人名片与 {{user}} 人设',
          body:
              '在个人名片填好昵称、身份与性格后，所有角色开场白和对话里的 {{user}} 都会自动替换为你的昵称，AI 也会牢记你的人设。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '2',
          title: '选择大模型通道（二选一）',
          body:
              '• 官方自带模型（最省心）：前往「我的钱包」核销兑换券或查看余额，选好官方模型即可开聊。\n'
              '• 自填第三方 API：前往「外观与全局设置」填好 Base URL 与 API Key，点「查询可用模型」勾选保存即可。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '3',
          title: '挑一位角色，直接开聊',
          body:
              '回到首页「酒馆」书架点开任意角色卡即可进入聊天室。用星号描写动作（如 *推门坐到吧台前*）能让回复更有画面感！',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _QuickActionChip(
              icon: Icons.badge_outlined,
              label: '编辑旅人名片',
              onTap: () => showUserProfileSheet(context),
            ),
            _QuickActionChip(
              icon: Icons.account_balance_wallet_outlined,
              label: '前往我的钱包',
              onTap: () => context.push('/wallet'),
            ),
            _QuickActionChip(
              icon: Icons.settings_outlined,
              label: '配置自填 API',
              onTap: () => context.push('/settings'),
            ),
          ],
        ),
      ],
    );

    final section2 = _GuideSectionCard(
      icon: Icons.chat_bubble_outline_rounded,
      iconColor: const Color(0xFF8B5CF6),
      title: '二、聊天室核心玩法与技巧',
      blur: prefs.glassBlur,
      children: const [
        _GuidePoint(
          title: '沉浸小说 / 气泡聊天一键切换',
          body: '点击聊天室顶部右上角图标，可在全宽沉浸小说排版与头像气泡聊天之间随时切换。',
        ),
        _GuidePoint(
          title: '重说、分支切换与自由编辑',
          body: '不满意当前回复？可直接重新生成、左右切换多个回答分支，或手动编辑/删除任意消息。',
        ),
        _GuidePoint(
          title: '折叠块自动美化',
          body:
              '<think> 思考过程、<状态栏>、<小剧场>、<记忆> 等内容会自动收起为精致折叠卡片，点击即可展开。',
        ),
        _GuidePoint(
          title: '电脑快捷键 & 断网续写',
          body:
              '电脑网页端按 Enter 直接发送，Shift + Enter 换行（兼容中文选词）；AI 回复在云端后台生成，锁屏或切后台回来依然完整续写。',
        ),
        _GuidePoint(
          title: '右上角 🎛️ 会话控制抽屉',
          body:
              '不退出聊天即可切换模型、调整上下文预算（32K~1M）、切换预设、绑定多本世界书或微调字号与背景遮罩。',
        ),
      ],
    );

    final section3 = _GuideSectionCard(
      icon: Icons.auto_stories_rounded,
      iconColor: const Color(0xFFEC4899),
      title: '三、导入角色卡与世界书',
      blur: prefs.glassBlur,
      children: [
        const _GuidePoint(
          title: 'PNG 角色卡原图直导（V1 / V2 / V3）',
          body:
              '支持直接选择 SillyTavern 的 .png 角色卡原图，自动提取人设、开场白、标签与内嵌世界书，并将原图自动保存为背景立绘！',
        ),
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.amber.withOpacityCompat(0.12),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: Colors.amber.withOpacityCompat(0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                size: 18,
                color: Colors.amber,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '防踩坑提醒：微信 / QQ 转发或保存 PNG 角色卡时务必勾选「原图」，否则会被转成 JPG 导致角色卡数据丢失。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        const _GuidePoint(
          title: '免费领取官方世界书 & 多书挂载',
          body:
              '在「世界书库」可免费领取精选世界书（部分还附赠专属配套角色卡）；聊天室控制面板支持单角色同时绑定多本世界书，并独立设置「静态常驻」或「动态按需触发」。',
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _QuickActionChip(
              icon: Icons.file_upload_outlined,
              label: '导入 PNG / JSON 角色卡',
              onTap: () => context.push('/create-tavern?import=1'),
            ),
            _QuickActionChip(
              icon: Icons.library_books_outlined,
              label: '导入个人世界书',
              onTap: () => context.push('/import-worldbook'),
            ),
          ],
        ),
      ],
    );

    final section4 = _GuideSectionCard(
      icon: Icons.palette_outlined,
      iconColor: const Color(0xFF10B981),
      title: '四、提示词预设、装扮与自定义背景',
      blur: prefs.glassBlur,
      children: [
        const _GuidePoint(
          title: '3 套官方开箱预设 + ST 预设导入导出',
          body:
              '内置「墨屿通用」「细腻文学」「深度扮演 CoT」3 套预设，支持拖拽排序、深度注入（Depth 0~20）与 SillyTavern 大文件无卡顿导入。',
        ),
        _GuidePoint(
          title: '${TavernThemePreset.values.length} 套二次元主题装扮与 2K 动态剧场',
          body:
              '在「个性装扮」中可随心切换含动态 MP4 / WebP 立绘、2K 宽屏剧场背景与 8 系氛围粒子在内的 ${TavernThemePreset.values.length} 套精选主题，同步联动配色与挂件框。',
        ),
        const _GuidePoint(
          title: '自定义专属背景与动态立绘',
          body:
              '支持本地上传动态 WebP / GIF / MP4、真 Live2D (.moc3) 或高清静图，可分别定制「首页背景」「全部聊天室」或「仅当前角色」背景，并实时调节遮罩浓度。',
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _QuickActionChip(
              icon: Icons.tune_rounded,
              label: '提示词预设中心',
              onTap: () => context.push('/presets'),
            ),
            _QuickActionChip(
              icon: Icons.wallpaper_rounded,
              label: '自定义专属背景',
              onTap: () => showCustomBackgroundSheet(context),
            ),
            _QuickActionChip(
              icon: Icons.phone_iphone_rounded,
              label: 'iPhone 添加到桌面教程',
              onTap: () => showIosPwaInstallGuideSheet(context),
            ),
          ],
        ),
      ],
    );

    final section5 = _GuideSectionCard(
      icon: Icons.help_outline_rounded,
      iconColor: const Color(0xFFF59E0B),
      title: '五、省费秘诀与常见问题 FAQ',
      blur: prefs.glassBlur,
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: tokens.accent.withOpacityCompat(0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: tokens.accent.withOpacityCompat(0.28),
            ),
          ),
          child: Text(
            '省费秘诀（KV-Cache 缓存命中）：墨屿酒馆底层对长对话做了静态前缀保护。连续对话时尽量不要频繁改动静态核心设定，就能持续触发高比例缓存命中，大幅降低 Token 消耗！',
            style: TextStyle(
              fontSize: 12.2,
              height: 1.5,
              color: tokens.primaryText,
            ),
          ),
        ),
        const _FaqItem(
          q: '导入 PNG 角色卡提示「未检测到角色卡数据」？',
          a: '通常是因为图片经微信或 QQ 转发时未勾选「原图」，被压缩成了普通图片。请让对方以「原图」或「文件」方式发送原始 .png 文件后再导入。',
        ),
        const _FaqItem(
          q: '发消息后提示余额不足或调用失败？',
          a: '使用官方模型请到「我的钱包」检查余额或核销兑换券；使用自填 API 请到「外观与全局设置」确认 Base URL、API Key 与模型名称是否正确。',
        ),
        const _FaqItem(
          q: 'iPhone 怎么像原生 APP 一样全屏使用？',
          a: '用 Safari 打开本网站，点底部「分享」→「添加到主屏幕」→「添加」，桌面就会生成带墨屿酒馆图标的独立全屏应用，永不掉签且自动更新。',
        ),
        const _FaqItem(
          q: '如何恢复默认的角色立绘背景？',
          a: '打开「自定义背景」弹窗，点击「恢复默认」或右上角「全部恢复默认」即可一键还原。',
        ),
      ],
    );

    if (isDesktop) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1160,
          stageKey: const Key('desktop_guide_stage'),
          title: '墨屿酒馆 · 新手指南',
          subtitle: '3 分钟快速开玩 · 角色卡 / 世界书防踩坑 · 提示词预设与省费 FAQ',
          glyph: TavernVectorGlyph.guide,
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 26),
            children: [
              welcomeBanner,
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        section1,
                        const SizedBox(height: 16),
                        section3,
                        const SizedBox(height: 16),
                        section4,
                      ],
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      children: [
                        section2,
                        const SizedBox(height: 16),
                        section5,
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: const Text(
          '墨屿酒馆 · 新手指南',
          style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700),
        ),
      ),
      body: TavernTabletContentConstraint(
        maxWidth: 740,
        horizontalPadding: 16,
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
          children: [
            welcomeBanner,
            const SizedBox(height: 16),
            section1,
            const SizedBox(height: 14),
            section2,
            const SizedBox(height: 14),
            section3,
            const SizedBox(height: 14),
            section4,
            const SizedBox(height: 14),
            section5,
          ],
        ),
      ),
    );
  }
}

class _GuideSectionCard extends StatelessWidget {
  const _GuideSectionCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.blur,
    required this.children,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final double blur;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GlassSurface(
      blur: blur,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: iconColor.withOpacityCompat(0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 17, color: iconColor),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }
}

class _GuideBullet extends StatelessWidget {
  const _GuideBullet({
    required this.badge,
    required this.title,
    required this.body,
  });

  final String badge;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          margin: const EdgeInsets.only(top: 1),
          decoration: BoxDecoration(
            color: tokens.accent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            badge,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                body,
                style: TextStyle(
                  fontSize: 12.2,
                  height: 1.5,
                  color: tokens.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _GuidePoint extends StatelessWidget {
  const _GuidePoint({
    required this.title,
    required this.body,
  });

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.circle, size: 6, color: tokens.accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.3,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.only(left: 13),
            child: Text(
              body,
              style: TextStyle(
                fontSize: 12.2,
                height: 1.5,
                color: tokens.secondaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickActionChip extends StatelessWidget {
  const _QuickActionChip({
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
    return ActionChip(
      avatar: Icon(icon, size: 15, color: tokens.accent),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: tokens.primaryText,
        ),
      ),
      backgroundColor: tokens.accent.withOpacityCompat(0.10),
      side: BorderSide(color: tokens.accent.withOpacityCompat(0.32)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      onPressed: onTap,
    );
  }
}

class _FaqItem extends StatelessWidget {
  const _FaqItem({
    required this.q,
    required this.a,
  });

  final String q;
  final String a;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 10),
        dense: true,
        title: Text(
          q,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: tokens.primaryText,
          ),
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              a,
              style: TextStyle(
                fontSize: 12.2,
                height: 1.55,
                color: tokens.secondaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
