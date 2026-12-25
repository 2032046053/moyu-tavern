import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/characters/data/mock_character_repository.dart';
import '../../features/characters/domain/portrait_media.dart';
import '../../features/settings/presentation/font_picker_sheet.dart';
import '../../features/settings/presentation/rp_typography_studio.dart';
import '../../features/worldbook/presentation/worldbook_controller.dart';
import '../../shared/widgets/desktop_cinema_fx.dart';
import '../../shared/widgets/desktop_command_palette.dart';
import '../theme/tavern_theme.dart';
import 'desktop_window_helper.dart';
import 'desktop_workspace_prefs.dart';

bool _paletteOpen = false;

/// 呼出墨屿酒馆桌面端全局 `Ctrl+K` 星穹命令面板：
/// 聚合全部角色卡（星标优先）、世界书、核心工作台导航与桌面端专属窗口/特效指令。
Future<void> openGlobalDesktopCommandPalette({
  required BuildContext context,
  required WidgetRef ref,
  required GoRouter router,
}) async {
  if (_paletteOpen) return;
  if (!context.mounted ||
      Navigator.maybeOf(context, rootNavigator: true) == null) {
    return;
  }
  final auth = ref.read(authControllerProvider);
  if (!auth.isAuthenticated) return;

  final tokens = tokensForPreset(ref.read(uiPreferencesProvider).preset);
  final uiPrefs = ref.read(uiPreferencesProvider);
  final uiPrefsNotifier = ref.read(uiPreferencesProvider.notifier);
  final desktopPrefs = ref.read(desktopWorkspacePrefsProvider);
  final desktopPrefsCtrl = ref.read(desktopWorkspacePrefsProvider.notifier);
  final characters = ref.read(characterListProvider);
  final books = ref
      .read(worldbookLibraryProvider)
      .booksForUser(auth.user?.id ?? 'u_guest');

  final entries = <DesktopPaletteEntry>[];

  // 1. 角色卡条目（星标置顶优先）
  final sortedChars = List.of(characters)
    ..sort((a, b) {
      final pa = desktopPrefs.isPinned(a.id) ? 0 : 1;
      final pb = desktopPrefs.isPinned(b.id) ? 0 : 1;
      if (pa != pb) return pa.compareTo(pb);
      final ra = desktopPrefs.recentCharacterIds.indexOf(a.id);
      final rb = desktopPrefs.recentCharacterIds.indexOf(b.id);
      if (ra != -1 || rb != -1) {
        if (ra == -1) return 1;
        if (rb == -1) return -1;
        return ra.compareTo(rb);
      }
      return 0;
    });

  for (final c in sortedChars) {
    final pinned = desktopPrefs.isPinned(c.id);
    final isDynamic = c.effectivePortraitType.isDynamic;
    entries.add(
      DesktopPaletteEntry(
        id: 'char_${c.id}',
        title: c.name,
        subtitle: c.tagline.isNotEmpty ? c.tagline : c.title,
        badge: pinned ? '★ 星标' : (isDynamic ? '动态立绘' : '角色卡'),
        icon: pinned
            ? Icons.star_rounded
            : (isDynamic
                ? Icons.auto_awesome_rounded
                : Icons.theater_comedy_rounded),
        kind: DesktopPaletteEntryKind.character,
        keywords: <String>[c.title, ...c.tags, if (isDynamic) '动态'],
        pinned: pinned,
        onSelected: () {
          desktopPrefsCtrl.recordRecentCharacter(c.id);
          router.push('/chat/${c.id}');
        },
      ),
    );
  }

  // 2. 世界书条目
  for (final book in books.take(24)) {
    entries.add(
      DesktopPaletteEntry(
        id: 'wb_${book.id}',
        title: book.title,
        subtitle: book.summary.isNotEmpty
            ? book.summary
            : '共 ${book.entries.length} 条世界设定条目',
        badge: '${book.entries.length} 条目',
        icon: Icons.menu_book_rounded,
        kind: DesktopPaletteEntryKind.worldbook,
        keywords: <String>['世界书', '设定', book.title],
        onSelected: () => router.push('/import-worldbook'),
      ),
    );
  }

  // 3. 高频工作台导航
  entries.addAll(<DesktopPaletteEntry>[
    DesktopPaletteEntry(
      id: 'nav_hall',
      title: '回到墨屿酒馆大厅',
      subtitle: '浏览全部酒馆旅伴、主题壁纸与星标收藏',
      shortcut: 'Alt+1',
      icon: Icons.home_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['大厅', '首页', 'hall', 'home'],
      onSelected: () => router.go('/'),
    ),
    DesktopPaletteEntry(
      id: 'nav_create',
      title: '打开角色工坊（新建角色卡）',
      subtitle: '定制人设、开场白、双比例 2K 动态立绘与情感音色',
      icon: Icons.brush_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['新建', '创建', '角色', '工坊'],
      onSelected: () => router.push('/create-tavern'),
    ),
    DesktopPaletteEntry(
      id: 'nav_model_hub',
      title: '模型与配音接口中心',
      subtitle: '管理对话大模型 Key、官方模型与情感 TTS 语音通道',
      shortcut: 'Ctrl+M',
      icon: Icons.hub_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['模型', 'api', 'key', '配音', 'tts', '语音'],
      onSelected: () => router.push('/model-hub'),
    ),
    DesktopPaletteEntry(
      id: 'nav_presets',
      title: '提示词预设与正则工坊',
      subtitle: '导入/编辑 SillyTavern 预设模板与正则渲染规则',
      icon: Icons.tune_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['预设', 'preset', '正则', '提示词'],
      onSelected: () => router.push('/presets'),
    ),
    DesktopPaletteEntry(
      id: 'nav_plugins',
      title: '第三方插件与扩展中心',
      subtitle: '安装兼容 SillyTavern 扩展包（GitHub / ZIP / JSON）与原生思考控制插件',
      icon: Icons.extension_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['插件', '扩展', 'plugin', 'extension', 'sillytavern', '双马尾', '沙盒'],
      onSelected: () => router.push('/plugins'),
    ),
    DesktopPaletteEntry(
      id: 'nav_wallet',
      title: '钱包与账单明细',
      subtitle: '查看酒馆余额、官方模型消耗记录与充值入口',
      icon: Icons.account_balance_wallet_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['钱包', '余额', '账单', 'wallet'],
      onSelected: () => router.push('/wallet'),
    ),
    DesktopPaletteEntry(
      id: 'nav_settings',
      title: '外观与全局桌面设置',
      subtitle: '调整字号、毛玻璃强度、本地动态立绘缓存与桌面端更新',
      shortcut: 'Ctrl+,',
      icon: Icons.settings_rounded,
      kind: DesktopPaletteEntryKind.navigation,
      keywords: const ['设置', 'settings', '缓存', '更新'],
      onSelected: () => router.push('/settings'),
    ),
  ]);

  // 4. 桌面端专属即时指令
  final isPinnedWin = desktopAlwaysOnTopNotifier.value;
  final isFull = desktopFullscreenNotifier.value;
  entries.addAll(<DesktopPaletteEntry>[
    DesktopPaletteEntry(
      id: 'act_theme_palette',
      title: '切换高定主题与氛围特效',
      subtitle: '当前主题：${uiPrefs.preset.label} · 23 套二次元动态壁纸一键换装',
      shortcut: 'Alt+P',
      icon: Icons.palette_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['主题', '换肤', '壁纸', 'theme'],
      onSelected: () {
        showDesktopThemePaletteDialog(
          context,
          currentPreset: uiPrefs.preset,
          onSelectPreset: uiPrefsNotifier.setPreset,
          currentEffectLevel: uiPrefs.effectLevel,
          onSelectEffectLevel: uiPrefsNotifier.setEffectLevel,
        );
      },
    ),
    DesktopPaletteEntry(
      id: 'act_font_studio',
      title: '切换阅读与界面字体（当前：${uiPrefs.fontPreset.label}）',
      subtitle: '10 款正版风格字体（霞鹜文楷 / 思源宋体 / 站酷小薇 / 软萌快乐 / 国风行楷等）',
      icon: Icons.font_download_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['字体', 'font', '文楷', '宋体', '行楷', '字号', '排版'],
      onSelected: () => showTavernFontStudioSheet(context),
    ),
    DesktopPaletteEntry(
      id: 'act_fullscreen',
      title: isFull ? '退出无边框全屏剧场' : '进入无边框全屏剧场',
      subtitle: '铺满整块显示器，沉浸式畅享 2K 动态立绘与对话',
      shortcut: 'F11',
      icon: isFull ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['全屏', 'fullscreen', '沉浸'],
      onSelected: () => toggleDesktopFullscreen(),
    ),
    DesktopPaletteEntry(
      id: 'act_always_on_top',
      title: isPinnedWin ? '取消桌面窗口置顶' : '开启桌面窗口置顶',
      subtitle: isPinnedWin
          ? '恢复普通窗口层级'
          : '让墨屿酒馆始终悬浮在最前，边工作边互动',
      icon: Icons.push_pin_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['置顶', '悬浮', 'top', 'pin'],
      onSelected: () async {
        final next = await toggleDesktopAlwaysOnTop();
        desktopPrefsCtrl.setWindowAlwaysOnTopPref(next);
      },
    ),
    DesktopPaletteEntry(
      id: 'act_cycle_view_mode',
      title: '切换大厅画廊密度（当前：${desktopPrefs.hallViewMode.label}）',
      subtitle: '在「剧场宽幅 / 精装海报 / 紧凑陈列」之间丝滑切换',
      icon: Icons.grid_view_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['视图', '布局', '海报', '宽幅', 'view'],
      onSelected: () {
        final list = DesktopHallViewMode.values;
        final next =
            list[(list.indexOf(desktopPrefs.hallViewMode) + 1) % list.length];
        desktopPrefsCtrl.setHallViewMode(next);
      },
    ),
    DesktopPaletteEntry(
      id: 'act_rp_typography',
      title: '正文 / 对话 / 内心 独立字体与配色工坊',
      subtitle: '分开自定义正文、人物对话与内心旁白的字体、颜色、粗细、字号与正斜体',
      icon: Icons.text_fields_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['对话', '内心', '旁白', '颜色', '粗细', '字号', '排版', '斜体'],
      onSelected: () {
        if (!context.mounted) return;
        showRpTypographyStudioSheet(context);
      },
    ),
    DesktopPaletteEntry(
      id: 'act_cycle_fx',
      title: '切换桌面 GPU 特效档位（当前：${desktopPrefs.fxProfile.label}）',
      subtitle: '影院满血（3D 倾角 + 指针追光 + 星尘视差）/ 平衡 / 静谧',
      icon: Icons.auto_fix_high_rounded,
      kind: DesktopPaletteEntryKind.action,
      keywords: const ['特效', 'fx', '粒子', '3d', '光效'],
      onSelected: () {
        final list = DesktopFxProfile.values;
        final next =
            list[(list.indexOf(desktopPrefs.fxProfile) + 1) % list.length];
        desktopPrefsCtrl.setFxProfile(next);
      },
    ),
  ]);

  _paletteOpen = true;
  desktopCommandPaletteOpenNotifier.value = true;
  try {
    await showDesktopCommandPalette(
      context: context,
      entries: entries,
      accentColor: tokens.accent,
      secondaryColor: tokens.secondaryAccent,
      surfaceColor: tokens.surfaceElevated,
      primaryTextColor: tokens.primaryText,
      secondaryTextColor: tokens.secondaryText,
      borderColor: tokens.glassBorder,
      isDark: tokens.isDark,
    );
  } finally {
    _paletteOpen = false;
    desktopCommandPaletteOpenNotifier.value = false;
  }
}
