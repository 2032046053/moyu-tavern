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
            '3 分钟带你玩转角色扮演、V2/V3 角色卡导入导出、多开场白世界线、世界书命中透视、Galgame 剧情存档、情感配音、整号备份迁移与 Windows 旗舰桌面交互。点击卡片内按钮可直达对应功能。',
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
          title: '选择大模型与语音通道（支持多模型混存）',
          body:
              '• 官方自带模型（最省心）：前往「我的钱包」核销兑换券或查看余额，选好官方模型即可开聊（后台自带主备容灾切换）。\n'
              '• 自填第三方 API：前往「模型与语音接口」填好 Base URL（标准中转通常以 /v1 结尾）与 API Key，支持单 Key 多选保存多模型、多 Key 混存及一键切回站长兜底模型。\n'
              '• Windows 桌面端专属：支持本机 ChatGPT / Gemini 官方订阅通道直连，高峰遇上游满载支持自动轻退避重试或错误条一键切换备用模型。',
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
              icon: Icons.hub_outlined,
              label: '模型与语音接口',
              onTap: () => context.push('/model-hub'),
            ),
            _QuickActionChip(
              icon: Icons.settings_outlined,
              label: '外观与全局设置',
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
          title: '伴侣好友日常私聊（与酒馆剧情跨模式记忆共享）',
          body:
              '可在首页「伴侣」标签或角色菜单中把已导入的角色卡加为日常好友：日常聊天采用微信式多短句连发、已读标、位置分享卡、原创贴纸、送礼、查岗与「TA 的手机」动态，自动继承酒馆剧情记忆与关系状态，也可一键把日常新记忆同步回酒馆，进入正剧时再一键切入酒馆剧场。',
        ),
        _GuidePoint(
          title: '消息气泡与 0% 透明清晰立绘定制工坊',
          body:
              '在「外观与设置」、聊天室右侧控制台或伴侣私聊菜单中均可打开「消息气泡与纯透背景工坊」：内置 6 套高颜值风格（晨雾柔纱 / 奶油半透 / 水光琉璃 / 樱花奶芙 / 星夜极光 / 纯透浮字），支持将「我的气泡」与「角色气泡」完全分开定制底色、透明度（可拉到 0% 透明浮字）、圆角、描边与水光质感；并支持一键将聊天舞台底纱与背景遮罩调至 0% 全透明零模糊，直接欣赏完整清晰的高清立绘。',
        ),
        _GuidePoint(
          title: '静谧赏画 · 成文优雅浮现（默认开启，告别流式跳屏）',
          body:
              '默认生成回复期间自动轻柔隐去对话文字、释放完整高清立绘供欣赏，待完整生成后再以顺滑淡入上浮动画一次性呈现（日常私聊支持多气泡错峰浮现）；生成中也可点「暂看」随时偷看，或在设置与聊天抽屉切回传统逐字流式。',
        ),
        _GuidePoint(
          title: '深度 RP 工具箱（搜索 / 金句书签 / Galgame 存档 / 导电子书）',
          body:
              '点击聊天室顶栏工具箱图标即可使用：剧情全文搜索、按角色持久化的金句书签收藏夹、Galgame 云端多世界线剧情存档（支持任意楼层分叉，读档前自动保存防丢备份），以及一键导出双主题精装 HTML 轻小说 / Markdown / TXT。',
        ),
        _GuidePoint(
          title: '世界书实时命中透视 &「✨ 灵感」卡文助手',
          body:
              '每条 AI 回复下方若触发了设定，会展示轻量「命中 N 条设定」徽章，点开可透视本轮动态唤醒的关键词与 Token 占用；卡文时点击输入框旁「✨ 灵感」即可生成温柔互动 / 推进剧情 / 整活反差 3 种风格回复建议。',
        ),
        _GuidePoint(
          title: '角色情感语音演绎（TTS）与三区独立字体排版',
          body:
              '点击 AI 回复旁「念台词」即可按 12 类剧情情感朗读台词（内置免费微软神经语音，也支持 Gemini / OpenAI / Fish Audio）；在「外观与设置」可选 10 款字体并分别定制正文、对话与内心旁白的字号、粗细与配色。',
        ),
        _GuidePoint(
          title: '沉浸小说 / 气泡切换 · 旅伴速切条 · 折叠块美化',
          body:
              '顶栏可一键切换沉浸小说/现代气泡模式；点顶栏人群图标可按需常驻「最近活跃旅伴速切条」（平时默认隐藏）；<think>、<状态栏>、<小剧场>、<记忆> 会自动渲染为精致折叠卡片。',
        ),
        _GuidePoint(
          title: '右上角 🎛️ 会话控制台 & 云端断网续写',
          body:
              '不退出聊天即可切换模型、调整上下文预算（32K~1M）、切换预设、挂载多本世界书或微调背景遮罩；AI 回复在云端后台生成，切后台或断网重连后依然完整续写。',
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
          title: 'PNG / JSON 角色卡双向导入与 V2 PNG 反向导出',
          body:
              '支持直接导入 SillyTavern V1 / V2 / V3 的 .png 角色卡原图或 JSON（自动提取人设、开场白、多开场白与内嵌世界书）；在角色卡片菜单、右键或聊天工具箱中还可随时反向导出带完整 chara 数据的标准 V2 PNG 角色卡。',
        ),
        const _GuidePoint(
          title: '角色卡多开场白（平行世界开局切换）',
          body:
              '支持在角色工坊自由添加多条「平行世界备用开场白」（兼容 alternate_greetings）；进入聊天室后在首楼直接点击 ◀ 1/N ▶ 即可切换不同时间线或场景开局。',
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
          title: '四合一高阶剧情工坊（群聊 / 世界线树 / 上下文编译器 / 剧情变量）',
          body:
              '在聊天室顶栏打开「剧情工具箱」即可直达：🎭 多角色群聊剧场（最多 6 人同台、4 种导演轮流策略、@点名与旁观静音，左翼立绘与情感声线随发言人自动联动）；🌿 世界线分支树（右键/长按任意楼层分叉、双线并排 Diff 对比、一键把高光剧情带回主线）；🧩 可视化上下文编译器（按真实 Prompt AST 查看每块 Token 占用、模拟 32K~1M 窗口截断、单轮排除/锁定与导演补充指令）；📊 结构化剧情状态档案（追踪信任/好感/体力/金钱/地点/道具/任务与自定义变量，气泡底部展示实时变化胶囊并支持一键版本回溯）。',
        ),
        const _GuidePoint(
          title: '3 套官方开箱预设 + 正则实时调试沙盒',
          body:
              '内置「墨屿通用」「细腻文学」「深度扮演 CoT」3 套预设，支持拖拽排序、深度注入（Depth 0~20）与 ST 预设导入导出；每条正则脚本均带「调试沙盒」，可双栏实时预览替换结果、命中次数与语法提示。',
        ),
        _GuidePoint(
          title: '${TavernThemePreset.values.length} 套二次元主题装扮与 2K 双比例动态剧场',
          body:
              '在「个性装扮」中可随心切换含动态 MP4 / WebP 立绘、2K 宽屏剧场背景与 8 系氛围粒子在内的 ${TavernThemePreset.values.length} 套精选主题，桌面端自动联动「9:16 竖版立绘 + 16:9 横版大背景」。',
        ),
        const _GuidePoint(
          title: '自定义专属背景、动态立绘与整号备份迁移',
          body:
              '支持本地上传动态 WebP / GIF / MP4、真 Live2D (.moc3) 或高清静图；在「外观与全局设置」可一键导出整号个人资产备份包（自建角色、世界书、预设、身份与金句书签，自动脱敏不含密码/密钥），支持跨号幂等恢复。',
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
          q: '自填中转 API 回复时报错 404 Not Found？',
          a: '绝大多数 OpenAI 兼容中转站的接口地址末尾需要带上 /v1（例如 https://你的中转域名/v1）。前往「模型与语音接口」补齐 /v1 后重新查询保存即可。',
        ),
        const _FaqItem(
          q: 'Windows 桌面端开启「关闭缩入托盘」后怎么恢复或彻底退出？',
          a: '点击系统右下角托盘图标、再按一次老板键，或直接重新双击桌面快捷方式（单实例防多开会自动唤起原窗）均可恢复窗口；在托盘图标上右键即可选择「彻底退出墨屿酒馆」。',
        ),
        const _FaqItem(
          q: '如何恢复默认的角色立绘背景？',
          a: '打开「自定义背景」弹窗，点击「恢复默认」或右上角「全部恢复默认」即可一键还原。',
        ),
      ],
    );

    final section6 = _GuideSectionCard(
      icon: Icons.keyboard_rounded,
      iconColor: const Color(0xFF38BDF8),
      title: '六、桌面端快捷键、托盘与高阶操作速查',
      blur: prefs.glassBlur,
      children: const [
        _ShortcutRow(keys: 'Ctrl + K', desc: '唤起全局星穹命令面板（搜索角色、世界书与快捷指令）'),
        _ShortcutRow(keys: 'Alt + 1 / 2 / 3', desc: '快速切换「酒馆大厅 / 世界书库 / 个性装扮」'),
        _ShortcutRow(keys: 'Ctrl + M', desc: '快捷打开「模型与语音接口」工作台'),
        _ShortcutRow(keys: 'Ctrl + ,', desc: '快捷打开「外观与全局设置」'),
        _ShortcutRow(keys: 'Ctrl + F', desc: '在聊天室内唤起剧情全文搜索（Esc 立即收起，精确滚动高亮定位）'),
        _ShortcutRow(keys: 'Ctrl + S', desc: '在聊天室内快速打开「创建 Galgame 剧情存档点」面板'),
        _ShortcutRow(keys: 'Ctrl + Shift + R', desc: '在聊天室内一键重新生成最新一条角色回复'),
        _ShortcutRow(keys: 'Alt + ← / →', desc: '快速切换最新一条角色回复的左右候选分支'),
        _ShortcutRow(keys: 'Esc', desc: '生成中按 Esc 立即停止生成；否则收起搜索栏或退出纯享立绘/全屏'),
        _ShortcutRow(keys: 'F11', desc: '进入或退出无边框全屏剧场模式'),
        _ShortcutRow(keys: 'Alt + F / H / P', desc: '聊天室内快速切换巨幕聚焦 / 纯享立绘 / 风格工坊'),
        _ShortcutRow(keys: 'Alt + ~（可改）', desc: '全局「老板键」：任意界面秒隐入系统托盘并立即静音配音，再按即刻恢复（在外观设置中开启与换键）'),
        _ShortcutRow(keys: 'Enter / Shift+Enter', desc: '发送消息 / 换行（兼容中文输入法选词）'),
        _ShortcutRow(keys: '托盘与静默自启', desc: '外观设置支持开启「关闭最小化到托盘」与「开机静默进托盘自启」，窗口位置尺寸自动记忆且支持单实例防多开'),
        _ShortcutRow(keys: '拖拽导入 & 右键', desc: '直接将 PNG/JSON 角色卡、世界书、预设或立绘壁纸拖进窗口即可一键导入；大厅角色卡与聊天气泡均支持原生右键菜单'),
      ],
    );

    final sectionPlayModes = _GuideSectionCard(
      icon: Icons.auto_awesome_rounded,
      iconColor: const Color(0xFFF59E0B),
      title: '七、6 大创新沉浸玩法',
      blur: prefs.glassBlur,
      children: [
        const _GuideBullet(
          badge: '1',
          title: '墨屿朋友圈（角色动态圈 & 修罗场）',
          body:
              '角色结合酒馆剧情与日常私聊记忆发布朋友圈动态，支持点赞与实时回复评论，其他好友还会串门吐槽吃醋！',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '2',
          title: '深夜语音电话连麦',
          body:
              '在伴侣聊天页右上角点击「📞 语音电话」即可进入全屏立绘连麦模式，自动使用免费微软神经语音或自配 TTS 连续播报，挂断后自动生成通话记录卡写入私聊与共享记忆。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '3',
          title: '偷看 TA 此刻心声 · 秘密日记本 · 按时段主动问候',
          body:
              '点击酒馆回复下方「🔮 心声」或长按伴侣消息可透视角色真实内心独白与心率；伴侣顶部可翻开「📔 秘密日记本」，通讯录支持按早午晚深夜接收伴侣主动关心问候。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '4',
          title: 'Galgame 视觉小说剧场模式',
          body:
              '在酒馆顶栏或设置中切换到「Galgame」排版模式，全屏高清立绘零遮挡，底部日式琉璃台词框搭配 3 枚风格分支选项与历史 Log 回看。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '5',
          title: 'TRPG 命运骰子检定 & 命运突发事件卡',
          body:
              '在酒馆输入框上方点击「🎲 骰子」可投掷 1D20 / 1D100 / 2D6 属性检定，大成功/大失败强制影响剧情走向；点击「🃏 事件卡」一键抽卡引爆剧情转折。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '6',
          title: '单人 AI 剧本杀 / 密室推理剧场',
          body:
              '内置 3 套官方精品推理本，也支持挑选书架上任意 2~4 张角色卡自定义开局。真凶底牌严格隔离，支持大厅对质、拉嫌疑人进小黑屋 1v1 私聊套话、现场搜证与指认结案评级。',
        ),
        const SizedBox(height: 10),
        const _GuideBullet(
          badge: '7',
          title: '墨屿游乐厅：微醺小游戏 · 吃瓜大乱斗 · 慢递信箱 · 拍立得 · 番茄自习室',
          body:
              '• 微醺小游戏厅：玩三档尺度真心话大冒险、心有灵犀默契考验，或请角色当塔罗占卜师抽 22 大阿卡纳为你解牌；\n'
              '• 跨次元吃瓜小剧场：挑选 2~3 位不同世界观角色同台飙戏辩论/修罗场，发弹幕拱火并颁发偏爱 MVP；\n'
              '• 墨屿慢递信箱：选 4 款信纸写手写长信，拆开火漆印章收角色走心回信与附赠信物；\n'
              '• 羁绊成就墙 & 拍立得相册：聊天消息支持一键「📸 定格拍立得」留存角色手写批注，并自动点亮 10 枚全站勋章；\n'
              '• 伴侣番茄自习室：选主角全屏立绘陪你专注学习/工作，支持雨夜/炉火/海浪氛围与「👀 摸鱼戳一下」实时监督。',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _QuickActionChip(
              icon: Icons.sports_esports_rounded,
              label: '进入墨屿游乐厅',
              onTap: () => context.push('/fun-hub'),
            ),
            _QuickActionChip(
              icon: Icons.auto_awesome_rounded,
              label: '进入墨屿朋友圈',
              onTap: () => context.push('/moments'),
            ),
            _QuickActionChip(
              icon: Icons.travel_explore_rounded,
              label: '开一局 AI 剧本杀',
              onTap: () => context.push('/mystery'),
            ),
          ],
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
                        const SizedBox(height: 16),
                        sectionPlayModes,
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
                        const SizedBox(height: 16),
                        section6,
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
            const SizedBox(height: 14),
            section6,
            const SizedBox(height: 14),
            sectionPlayModes,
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

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow({
    required this.keys,
    required this.desc,
  });

  final String keys;
  final String desc;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: tokens.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.10),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: tokens.accent.withOpacityCompat(0.32),
                width: 0.75,
              ),
            ),
            child: Text(
              keys,
              style: TextStyle(
                fontSize: 11.4,
                fontWeight: FontWeight.w700,
                color: tokens.accent,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                desc,
                style: TextStyle(
                  fontSize: 12.2,
                  height: 1.45,
                  color: tokens.secondaryText,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
