import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/android_update.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/platform/desktop_window_helper.dart';
import '../../../core/platform/desktop_workspace_prefs.dart';
import '../../../core/platform/windows_media_cache.dart';
import '../../../core/portrait_cache.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../core/windows_update.dart';
import '../../../shared/widgets/ios_pwa_install_guide.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/change_password_sheet.dart';
import '../../auth/presentation/two_factor_sheet.dart';
import '../../auth/presentation/user_profile_sheet.dart';
import 'client_download_sheet.dart';
import 'custom_background_sheet.dart';
import 'font_picker_sheet.dart';
import 'media_cache_tile.dart';
import 'personal_backup_tile.dart';
import 'rp_typography_studio.dart';
import 'update_changelog_sheet.dart';
import 'widgets/bubble_style_studio_sheet.dart';

/// 全局设置与外观偏好页面（对话与配音大模型密钥接口已独立至「模型与语音接口」抽屉）
class AppSettingsScreen extends ConsumerStatefulWidget {
  const AppSettingsScreen({super.key});

  @override
  ConsumerState<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends ConsumerState<AppSettingsScreen> {
  ({int fileCount, int totalBytes})? _winCacheStats;
  bool _clearingWinCache = false;
  bool _winAutoStart = false;
  bool _updatingAutoStart = false;
  int _skippedUpdateBuild = 0;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      await ref.read(characterVoiceProvider.notifier).refreshEngineStatus();
    });
    if (supportsWindowsUpdate) {
      _refreshWindowsCacheStats();
      _refreshWindowsAutoStart();
      _refreshSkippedUpdateBuild();
    } else if (supportsApkUpdate) {
      _refreshSkippedUpdateBuild();
    }
  }

  Future<void> _refreshSkippedUpdateBuild() async {
    final skipped = supportsWindowsUpdate
        ? await getSkippedWindowsUpdateBuild()
        : (supportsApkUpdate ? await getSkippedAndroidUpdateBuild() : 0);
    if (!mounted) return;
    setState(() => _skippedUpdateBuild = skipped);
  }

  Future<void> _restoreSkippedUpdateReminder() async {
    if (supportsWindowsUpdate) {
      await clearSkippedWindowsUpdateBuild();
    } else if (supportsApkUpdate) {
      await clearSkippedAndroidUpdateBuild();
    }
    if (!mounted) return;
    setState(() => _skippedUpdateBuild = 0);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已恢复新版本自动更新提醒')),
    );
  }

  Future<void> _refreshWindowsAutoStart() async {
    final enabled = await getDesktopAutoStartEnabled();
    if (!mounted) return;
    setState(() => _winAutoStart = enabled);
  }

  Future<void> _toggleWindowsAutoStart(bool next) async {
    if (_updatingAutoStart) return;
    setState(() => _updatingAutoStart = true);
    final ok = await setDesktopAutoStartEnabled(next);
    if (!mounted) return;
    setState(() {
      _updatingAutoStart = false;
      if (ok) _winAutoStart = next;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? (next ? '已开启开机自动启动（静默缩入托盘）' : '已取消开机自动启动')
              : '修改开机自启动失败，请检查系统权限',
        ),
      ),
    );
  }

  Future<void> _refreshWindowsCacheStats() async {
    final stats = await getWindowsMediaCacheStats();
    if (!mounted) return;
    setState(() => _winCacheStats = stats);
  }

  Future<void> _confirmClearWindowsCache() async {
    if (_clearingWinCache) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('清理桌面端动态立绘缓存'),
        content: const Text(
          '清理后可释放本地硬盘空间；下次切换动态立绘角色时将重新从云端自动缓存到本地。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('立即清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearingWinCache = true);
    try {
      await clearWindowsMediaCache();
      await _refreshWindowsCacheStats();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已清空 Windows 本地动态立绘磁盘缓存')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _clearingWinCache = false);
      }
    }
  }

  Widget _buildUpdateAndCacheCard(
    TavernThemeTokens tokens,
    UiPreferences prefs,
  ) {
    final winStats = _winCacheStats;
    final winCacheSubtitle = _clearingWinCache
        ? '正在清理本地媒体缓存…'
        : (winStats == null
            ? '正在统计已缓存的高清动态立绘…'
            : (winStats.fileCount == 0
                ? '暂无缓存（上限 500 MB · 再次切换同角色秒开无缓冲）'
                : '已缓存 ${winStats.fileCount} 个动态立绘 · 占用 ${formatApkSizeMb(winStats.totalBytes)} / 500 MB'));
    final showTopDivider =
        supportsApkUpdate || supportsPortraitCache || supportsWindowsUpdate;

    return _SettingsGroupCard(
      title: '客户端下载、更新与本地缓存',
      blur: prefs.glassBlur,
      children: [
        if (supportsApkUpdate)
          ValueListenableBuilder<ApkUpdateProgress>(
            valueListenable: apkUpdateProgress,
            builder: (context, progress, _) {
              final isDownloading = progress.isActiveDownload;
              final isReady = progress.stage == ApkUpdateStage.readyToInstall;
              final isFailedResume =
                  progress.stage == ApkUpdateStage.failed &&
                      progress.release != null;
              final canResume = isFailedResume && progress.downloadedBytes > 0;
              final titleText = isReady
                  ? '新版本 Build #${progress.release?.build ?? ''} 已就绪'
                  : (isDownloading
                      ? (progress.stage == ApkUpdateStage.retrying
                          ? '正在重连续传 · Build #${progress.release?.build ?? ''}'
                          : '后台下载更新中 · Build #${progress.release?.build ?? ''}')
                      : (canResume
                          ? '更新已暂停 · Build #${progress.release?.build ?? ''}'
                          : '检查应用更新'));
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      isReady
                          ? Icons.install_mobile_rounded
                          : (isDownloading
                              ? Icons.downloading_rounded
                              : (canResume
                                  ? Icons.play_circle_outline_rounded
                                  : Icons.system_update_rounded)),
                      color: tokens.accent,
                    ),
                    title: Text(
                      titleText,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: (isReady || canResume)
                            ? tokens.accent
                            : tokens.primaryText,
                      ),
                    ),
                    subtitle: Text(
                      progress.progressSummary,
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.secondaryText,
                      ),
                    ),
                    trailing: (isReady || isFailedResume)
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              isReady
                                  ? '安装'
                                  : (canResume ? '继续下载' : '重试'),
                              style: const TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          )
                        : (isDownloading
                            ? OutlinedButton(
                                key: const Key('settings_apk_progress_btn'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  minimumSize: const Size(0, 28),
                                ),
                                onPressed: showAndroidDownloadProgressDialog,
                                child: Text(
                                  progress.percentInt != null
                                      ? '${progress.percentInt}% · 暂停'
                                      : '进度',
                                  style: const TextStyle(fontSize: 11.8),
                                ),
                              )
                            : Icon(
                                Icons.chevron_right_rounded,
                                color: tokens.secondaryText,
                              )),
                    onTap: isReady
                        ? promptInstallDownloadedApk
                        : (isDownloading
                            ? showAndroidDownloadProgressDialog
                            : (isFailedResume
                                ? () => startBackgroundApkUpdate(
                                      progress.release!,
                                      installedBuild: progress.installedBuild,
                                    )
                                : () => checkApkUpdate(manual: true))),
                  ),
                  if (isDownloading || canResume)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          minHeight: 3.5,
                          value: progress.fraction,
                          color: tokens.accent,
                          backgroundColor:
                              tokens.glassBorder.withOpacityCompat(0.45),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        if (supportsApkUpdate && supportsPortraitCache)
          const Divider(height: 12),
        if (supportsPortraitCache) const MediaCacheTile(compact: true),
        if (supportsWindowsUpdate) ...[
          ValueListenableBuilder<WindowsUpdateProgress>(
            valueListenable: windowsUpdateProgress,
            builder: (context, progress, _) {
              final isDownloading = progress.isActiveTransfer;
              final isReady =
                  progress.stage == WindowsUpdateStage.readyToInstall;
              final isFailedResume =
                  progress.stage == WindowsUpdateStage.failed &&
                      progress.release != null;
              final canResume = isFailedResume && progress.downloadedBytes > 0;
              final titleText = isReady
                  ? '桌面端新版 Build #${progress.release?.build ?? ''} 已就绪'
                  : (isDownloading
                      ? (progress.stage == WindowsUpdateStage.verifying
                          ? '正在校验桌面端安装包 · Build #${progress.release?.build ?? ''}'
                          : (progress.stage == WindowsUpdateStage.retrying
                              ? '桌面端更新重连续传中 · Build #${progress.release?.build ?? ''}'
                              : '后台下载桌面端新版 · Build #${progress.release?.build ?? ''}'))
                      : (canResume
                          ? '桌面端更新已暂停 · Build #${progress.release?.build ?? ''}'
                          : '检查 Windows 桌面端更新'));
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    key: const Key('settings_windows_update_tile'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      isReady
                          ? Icons.system_update_alt_rounded
                          : (isDownloading
                              ? Icons.downloading_rounded
                              : (canResume
                                  ? Icons.play_circle_outline_rounded
                                  : Icons.desktop_windows_rounded)),
                      color: tokens.accent,
                    ),
                    title: Text(
                      titleText,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: (isReady || canResume)
                            ? tokens.accent
                            : tokens.primaryText,
                      ),
                    ),
                    subtitle: Text(
                      progress.summary,
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.secondaryText,
                      ),
                    ),
                    trailing: (isReady || isFailedResume)
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              isReady
                                  ? '安装'
                                  : (canResume ? '继续下载' : '重试'),
                              style: const TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          )
                        : (isDownloading
                            ? OutlinedButton(
                                key: const Key('settings_windows_progress_btn'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  minimumSize: const Size(0, 28),
                                ),
                                onPressed: showWindowsDownloadProgressDialog,
                                child: Text(
                                  progress.stage == WindowsUpdateStage.verifying
                                      ? '校验中'
                                      : (progress.percentInt != null
                                          ? '${progress.percentInt}% · 暂停'
                                          : '查看'),
                                  style: const TextStyle(fontSize: 11.8),
                                ),
                              )
                            : Icon(
                                Icons.chevron_right_rounded,
                                color: tokens.secondaryText,
                              )),
                    onTap: isReady
                        ? promptInstallDownloadedWindowsUpdate
                        : (isDownloading
                            ? showWindowsDownloadProgressDialog
                            : (isFailedResume
                                ? () => startWindowsBackgroundDownload(
                                      progress.release!,
                                    )
                                : () => checkWindowsUpdate(manual: true))),
                  ),
                  if (isDownloading || canResume)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          minHeight: 3.5,
                          value: progress.fraction,
                          color: tokens.accent,
                          backgroundColor:
                              tokens.glassBorder.withOpacityCompat(0.45),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          const Divider(height: 12),
          ListTile(
            key: const Key('settings_windows_media_cache_tile'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(Icons.video_library_rounded, color: tokens.accent),
            title: Text(
              '本地动态立绘高速磁盘缓存',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
            subtitle: Text(
              winCacheSubtitle,
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
            trailing: TextButton(
              onPressed:
                  _clearingWinCache || (winStats?.fileCount ?? 0) == 0
                      ? null
                      : _confirmClearWindowsCache,
              child: const Text('清理'),
            ),
          ),
          const Divider(height: 12),
          Consumer(
            builder: (context, ref, _) {
              final dPrefs = ref.watch(desktopWorkspacePrefsProvider);
              final dCtrl = ref.read(desktopWorkspacePrefsProvider.notifier);
              const combos = <(String, String)>[
                ('alt+grave', 'Alt + ~'),
                ('ctrl+shift+h', 'Ctrl+Shift+H'),
                ('alt+q', 'Alt + Q'),
              ];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    key: const Key('settings_windows_tray_row'),
                    children: [
                      Icon(Icons.vertical_align_bottom_rounded,
                          size: 20, color: tokens.accent),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '关闭窗口时最小化到系统托盘',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                            Text(
                              '点右上角关闭缩入右下角托盘，后台生成与本机订阅不断线',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        value: dPrefs.closeToTray,
                        onChanged: dCtrl.setCloseToTray,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    key: const Key('settings_windows_autostart_row'),
                    children: [
                      Icon(Icons.power_settings_new_rounded,
                          size: 20, color: tokens.accent),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '开机自动启动（静默进托盘）',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                            Text(
                              '开机后自动在右下角托盘待命，不弹窗打扰，随时用老板键唤出',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        value: _winAutoStart,
                        onChanged: _updatingAutoStart
                            ? null
                            : _toggleWindowsAutoStart,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    key: const Key('settings_windows_boss_key_row'),
                    children: [
                      Icon(Icons.visibility_off_rounded,
                          size: 20, color: tokens.accent),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '启用全局「老板键」（瞬隐窗口 + 静音）',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                            Text(
                              '任意界面按快捷键秒隐入托盘并暂停配音，再按一次即刻恢复',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        value: dPrefs.bossKeyEnabled,
                        onChanged: (v) => dCtrl.setBossKey(enabled: v),
                      ),
                    ],
                  ),
                  if (dPrefs.bossKeyEnabled) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.only(left: 32),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final item in combos)
                            ChoiceChip(
                              label: Text(item.$2,
                                  style: const TextStyle(fontSize: 12)),
                              selected: dPrefs.bossKeyCombo == item.$1,
                              onSelected: (_) =>
                                  dCtrl.setBossKey(combo: item.$1),
                            ),
                          OutlinedButton.icon(
                            onPressed: hideDesktopWindowToTray,
                            icon: const Icon(Icons.bolt_rounded, size: 15),
                            label: const Text('立即隐身测试',
                                style: TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
        if (!supportsWindowsUpdate) ...[
          if (showTopDivider) const Divider(height: 12),
          ListTile(
            key: const Key('settings_download_clients_tile'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: TavernVectorIcon(
              TavernVectorGlyph.download,
              size: 20,
              color: tokens.accent,
            ),
            title: Text(
              '下载 Windows 桌面版 / 安卓 APK',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
            subtitle: Text(
              '直连下载原生安装包、绿色便携版与安卓签名版，支持全端账号云同步',
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
            trailing: Icon(
              Icons.chevron_right_rounded,
              color: tokens.secondaryText,
            ),
            onTap: () => showClientDownloadSheet(context),
          ),
        ],
        if (_skippedUpdateBuild > 0) ...[
          const Divider(height: 12),
          Row(
            children: [
              Icon(
                Icons.notifications_off_outlined,
                size: 17,
                color: tokens.secondaryText,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '已忽略 Build #$_skippedUpdateBuild 自动提醒',
                  style: TextStyle(
                    fontSize: 12.4,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
              TextButton(
                key: const Key('settings_clear_skipped_update_btn'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _restoreSkippedUpdateReminder,
                child: const Text('恢复提醒'),
              ),
            ],
          ),
        ],
        const Divider(height: 12),
        ListTile(
          key: const Key('settings_update_changelog_tile'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(
            Icons.new_releases_outlined,
            size: 20,
            color: tokens.accent,
          ),
          title: Text(
            '版本更新日志与公告',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '随时回看 Windows 桌面端与安卓端近期新增功能与修复说明',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showAppChangelogSheet(context),
        ),
        const Divider(height: 12),
        ListTile(
          key: const Key('settings_plugins_center_tile'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(
            Icons.extension_rounded,
            size: 20,
            color: tokens.accent,
          ),
          title: Text(
            '第三方插件与扩展中心',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '安装兼容 SillyTavern 扩展包（GitHub / ZIP / JSON）与原生思考控制插件',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => context.push('/plugins'),
        ),
      ],
    );
  }

  Widget _buildModelHubShortcutCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    TavernUser? user,
  ) {
    final voiceState = ref.watch(characterVoiceProvider);
    final llmEnabled = user?.enabledSavedLlmModels.length ?? 0;
    final llmTotal = user?.savedLlmModels.length ?? 0;
    final ttsEnabled = voiceState.enabledSavedTtsModels.length;
    final ttsTotal = voiceState.savedTtsModels.length;
    final activeModelLabel = (user?.customLlmModel.isNotEmpty ?? false)
        ? user!.customLlmModel
        : '${user?.globalDefaultLlm.model ?? 'deepseek-chat'}（全局兜底）';

    return _SettingsGroupCard(
      title: '模型与语音接口中心（已独立为专属抽屉）',
      blur: prefs.glassBlur,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.accent.withOpacityCompat(0.09),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: tokens.accent.withOpacityCompat(0.26)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  TavernVectorIcon(
                    TavernVectorGlyph.modelHub,
                    size: 18,
                    color: tokens.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '支持单 Key 多选勾选保存多个模型，每条独立启用 / 关闭 / 删除',
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '对话大模型：$activeModelLabel（已启用 $llmEnabled / $llmTotal 个）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
              ),
              const SizedBox(height: 3),
              Text(
                '配音大模型：${voiceState.activeEngineDisplayName}（个人已启用 $ttsEnabled / $ttsTotal 个）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
              ),
            ],
          ),
        ),
        const SizedBox(height: 11),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: () => context.push('/model-hub'),
                icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                label: const Text(
                  '管理对话大模型',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: tokens.accent,
                  side: BorderSide(color: tokens.accent.withOpacityCompat(0.55)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: () => context.push('/model-hub?tab=tts'),
                icon: const Icon(Icons.record_voice_over_rounded, size: 16),
                label: const Text(
                  '管理配音模型',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildThemePreferenceCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    UiPreferencesNotifier prefsNotifier,
    TavernUser? user, {
    required bool isDesktop,
  }) {
    final visiblePresets = TavernThemePreset.values.where((preset) {
      if (user?.gender == 'female') return preset.isHusbandTheme;
      if (user?.gender == 'male') return !preset.isHusbandTheme;
      return true;
    }).toList();

    return _SettingsGroupCard(
      title: user?.gender == 'female'
          ? '主题与视觉风格（女生专属 · 心动男神）'
          : user?.gender == 'male'
              ? '主题与视觉风格（男生专属 · 少女与经典）'
              : '主题与视觉风格',
      blur: prefs.glassBlur,
      children: [
        Text(
          '账号性别与主题分区（切换后自动跳转对应风格与 APP 图标）',
          style: TextStyle(fontSize: 12, color: tokens.secondaryText),
        ),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: 'male',
              label: Text(
                '男生',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.male_rounded, size: 15),
            ),
            ButtonSegment(
              value: 'female',
              label: Text(
                '女生',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.female_rounded, size: 15),
            ),
            ButtonSegment(
              value: '',
              label: Text(
                '全部',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
              icon: Icon(Icons.auto_awesome_outlined, size: 14),
            ),
          ],
          selected: {
            (user?.gender == 'male' || user?.gender == 'female')
                ? user!.gender
                : '',
          },
          onSelectionChanged: (selected) async {
            final nextGender = selected.first;
            final err = await ref
                .read(authControllerProvider.notifier)
                .updateGender(nextGender);
            if (!context.mounted) return;
            final label = nextGender == 'female'
                ? '已切换为「女生 · 心动男神主题与金发帅哥图标」'
                : nextGender == 'male'
                    ? '已切换为「男生 · 少女与经典主题」'
                    : '已切换为「显示全部 ${TavernThemePreset.values.length} 套主题」';
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(err ?? label)),
            );
          },
        ),
        const Divider(height: 20),
        if (isDesktop)
          LayoutBuilder(
            builder: (ctx, c) {
              final cols = c.maxWidth >= 460 ? 2 : 1;
              final itemW =
                  cols == 2 ? (c.maxWidth - 10) / 2 : c.maxWidth;
              return Wrap(
                spacing: 10,
                runSpacing: 9,
                children: visiblePresets.map((preset) {
                  final selected = prefs.preset == preset;
                  final presetTokens = tokensForPreset(preset);
                  return SizedBox(
                    width: itemW,
                    child: TavernPressScale(
                      pressedScale: 0.97,
                      child: Material(
                        color: selected
                            ? tokens.accent.withOpacityCompat(
                                tokens.isDark ? 0.18 : 0.11,
                              )
                            : tokens.surfaceGlass.withOpacityCompat(
                                tokens.isDark ? 0.45 : 0.65,
                              ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: selected
                                ? tokens.accent
                                : tokens.glassBorder,
                            width: selected ? 1.5 : 1.0,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => prefsNotifier.setPreset(preset),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
                            child: Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(9),
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: [
                                        presetTokens.accent,
                                        presetTokens.secondaryAccent,
                                      ],
                                    ),
                                    border: Border.all(
                                      color: Colors.white.withOpacityCompat(0.45),
                                      width: 1,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: selected
                                      ? const Icon(
                                          Icons.check_rounded,
                                          size: 15,
                                          color: Colors.white,
                                        )
                                      : null,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              preset.label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.8,
                                                fontWeight: selected
                                                    ? FontWeight.w800
                                                    : FontWeight.w600,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              preset.effectBadgeLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11.0,
                                                color: tokens.accent,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 1.5),
                                      Text(
                                        preset.subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.6,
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
                  );
                }).toList(),
              );
            },
          )
        else
          ...visiblePresets.map((preset) {
            final selected = prefs.preset == preset;
            return ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? tokens.accent : tokens.secondaryText,
                size: 20,
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      preset.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      preset.effectBadgeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.6,
                        color: tokens.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              subtitle: Text(
                preset.subtitle,
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              onTap: () => prefsNotifier.setPreset(preset),
            );
          }),
      ],
    );
  }

  Widget _buildTypographyAndBackgroundCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    UiPreferencesNotifier prefsNotifier,
  ) {
    return _SettingsGroupCard(
      title: '自定义背景与对话排版',
      blur: prefs.glassBlur,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.wallpaper_rounded, color: tokens.accent),
          title: Text(
            '自定义首页 / 侧边栏 / 聊天室背景',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            prefs.hasAnyCustomBackground
                ? '已设置自定义背景（支持动态 WebP / GIF / MP4 / Live2D）'
                : '支持上传动态 WebP / GIF / MP4、Live2D 或静态高清壁纸',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showCustomBackgroundSheet(context),
        ),
        const Divider(height: 18),
        Text(
          '切换应用图标 (APP Icon)',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Android 手机端可动态切换桌面 App 图标（部分系统需返回桌面等待 1~3 秒刷新）；网页端同步切换标签页图标',
          style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
        ),
        const SizedBox(height: 10),
        Row(
          children: AppIconStyle.values.map((style) {
            final selected = prefs.appIconStyle == style;
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  right: style == AppIconStyle.values.first ? 10 : 0,
                ),
                child: TavernPressScale(
                  pressedScale: 0.97,
                  child: Material(
                    color: selected
                        ? tokens.accent.withOpacityCompat(0.12)
                        : tokens.surfaceGlass,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: selected ? tokens.accent : tokens.glassBorder,
                        width: selected ? 1.6 : 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () {
                        prefsNotifier.setAppIconStyle(style);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              '已切换桌面与应用图标为「${style.label}」（返回手机桌面稍候生效）',
                            ),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(11),
                              child: Image.asset(
                                style.previewAsset,
                                width: 44,
                                height: 44,
                                cacheWidth: (44 * MediaQuery.devicePixelRatioOf(context)).round(),
                                fit: BoxFit.cover,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    style.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    selected ? '使用中 ✓' : '点击切换',
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: selected
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                      color: selected
                                          ? tokens.accent
                                          : tokens.secondaryText,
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
              ),
            );
          }).toList(),
        ),
        if (kIsWeb) ...[
          const Divider(height: 18),
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(Icons.phone_iphone_rounded, color: tokens.accent),
            title: Text(
              '安装到 iPhone / iPad 桌面（iOS 全屏 APP）',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
            subtitle: Text(
              '查看 Safari 添加到主屏幕 3 步指南，免签名、永不过期',
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
            trailing: Icon(
              Icons.chevron_right_rounded,
              color: tokens.secondaryText,
            ),
            onTap: () => showIosPwaInstallGuideSheet(context),
          ),
        ],
        const Divider(height: 18),
        SegmentedButton<ReadingMode>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: ReadingMode.immersive,
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('沉浸', style: TextStyle(fontSize: 12)),
              ),
              icon: Icon(Icons.auto_stories_outlined, size: 15),
            ),
            ButtonSegment(
              value: ReadingMode.bubble,
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('气泡', style: TextStyle(fontSize: 12)),
              ),
              icon: Icon(Icons.chat_bubble_outline_rounded, size: 15),
            ),
            ButtonSegment(
              value: ReadingMode.galgame,
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('Gal', style: TextStyle(fontSize: 12)),
              ),
              icon: Icon(Icons.theater_comedy_outlined, size: 15),
            ),
          ],
          selected: {prefs.readingMode},
          onSelectionChanged: (s) => prefsNotifier.setReadingMode(s.first),
        ),
        const SizedBox(height: 16),
        Text(
          '阅读与界面字体（${TavernFontPreset.values.length} 款精选）',
          style: TextStyle(
            fontSize: 13.8,
            fontWeight: FontWeight.w700,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Windows 桌面端、Android APP 与网页端均可自由切换，云端艺术字体首次选择自动缓存',
          style: TextStyle(fontSize: 12, color: tokens.secondaryText),
        ),
        const SizedBox(height: 10),
        const TavernFontInlineSelector(),
        const SizedBox(height: 14),
        const RpTypographyQuickCard(),
        const SizedBox(height: 12),
        const ChatBubbleStyleQuickCard(),
        const SizedBox(height: 16),
        _SettingSlider(
          label: '默认正文字号',
          valueLabel: prefs.fontSize.toStringAsFixed(1),
          value: prefs.fontSize.clamp(12.0, 24.0),
          min: 12.0,
          max: 24.0,
          accent: tokens.accent,
          onChanged: prefsNotifier.setFontSize,
        ),
        _SettingSlider(
          label: '聊天舞台底纱（0%纯透看立绘）',
          valueLabel: prefs.chatStageOpacity <= 0.02
              ? '0% 纯透'
              : '${(prefs.chatStageOpacity * 100).round()}%',
          value: prefs.chatStageOpacity.clamp(0.0, 1.0),
          min: 0.0,
          max: 1.0,
          accent: tokens.accent,
          onChanged: prefsNotifier.setChatStageOpacity,
        ),
        _SettingSlider(
          label: '聊天页立绘压暗遮罩（可拉0%）',
          valueLabel: prefs.backdropDim <= 0.01
              ? '0% 原画'
              : '${(prefs.backdropDim * 100).round()}%',
          value: prefs.backdropDim.clamp(0.0, 0.85),
          min: 0.0,
          max: 0.85,
          accent: tokens.accent,
          onChanged: prefsNotifier.setBackdropDim,
        ),
        _SettingSlider(
          label: '全局毛玻璃模糊强度（0为零模糊）',
          valueLabel: prefs.glassBlur.toStringAsFixed(0),
          value: prefs.glassBlur.clamp(0.0, 28.0),
          min: 0.0,
          max: 28.0,
          accent: tokens.accent,
          onChanged: prefsNotifier.setGlassBlur,
        ),
        const Divider(height: 20),
        Text(
          '主题氛围特效强度（8 系电影级粒子与光影）',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 8),
        SegmentedButton<AmbientEffectLevel>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: AmbientEffectLevel.minimal,
              label: Text(
                '极简',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
            ButtonSegment(
              value: AmbientEffectLevel.standard,
              label: Text(
                '精致',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
            ButtonSegment(
              value: AmbientEffectLevel.vivid,
              label: Text(
                '华丽',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          selected: {prefs.effectLevel},
          onSelectionChanged: (s) => prefsNotifier.setEffectLevel(s.first),
        ),
        const SizedBox(height: 6),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          activeThumbColor: tokens.accent,
          title: Text(
            '静态立绘 / 壁纸 2.5D 微呼吸律动',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '赋予静态立绘与 1080P 壁纸柔和呼吸感（动态 WebP/MP4/Live2D 自动跳过）',
            style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
          ),
          value: prefs.portraitBreathing,
          onChanged: prefsNotifier.setPortraitBreathing,
        ),
        const Divider(height: 12),
        SwitchListTile.adaptive(
          key: const Key('settings_cinematic_reveal_switch'),
          contentPadding: EdgeInsets.zero,
          title: Text(
            '静谧赏画 · 成文优雅浮现（告别吐字乱跳）',
            style: TextStyle(
              fontSize: 14.2,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '生成回复期间隐去对话文字、清晰欣赏背景立绘，生成完毕后整段柔和浮现；关闭后恢复实时逐字流式',
            style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
          ),
          value: prefs.cinematicRevealGeneration,
          onChanged: prefsNotifier.setCinematicRevealGeneration,
        ),
      ],
    );
  }

  Widget _buildCharacterVoiceTtsCard(
    TavernThemeTokens tokens,
    UiPreferences prefs,
  ) {
    final voiceState = ref.watch(characterVoiceProvider);
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);

    return _SettingsGroupCard(
      title: '角色情感配音 (TTS) 与朗读偏好',
      blur: prefs.glassBlur,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.accent.withOpacityCompat(0.10),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: tokens.accent.withOpacityCompat(0.26)),
          ),
          child: Row(
            children: [
              Icon(Icons.record_voice_over_rounded, size: 17, color: tokens.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '当前生效引擎：${voiceState.activeEngineDisplayName}',
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          activeThumbColor: tokens.accent,
          title: Text(
            '剧情写完后自动朗读角色台词',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '开启后角色每次回复结束自动结合动作情绪开口演播',
            style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
          ),
          value: voiceState.autoSpeakReplies,
          onChanged: voiceCtrl.setAutoSpeakReplies,
        ),
        const SizedBox(height: 6),
        SegmentedButton<VoiceReadMode>(
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          segments: const [
            ButtonSegment(
              value: VoiceReadMode.dialogueOnly,
              label: Text(
                '仅演台词',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
            ButtonSegment(
              value: VoiceReadMode.fullStory,
              label: Text(
                '旁白+台词全文',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          selected: {voiceState.preferredReadMode},
          onSelectionChanged: (s) => voiceCtrl.setPreferredReadMode(s.first),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: tokens.accent,
              side: BorderSide(color: tokens.accent.withOpacityCompat(0.5)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            onPressed: () => context.push('/model-hub?tab=tts'),
            icon: const Icon(Icons.tune_rounded, size: 17),
            label: const Text('前往「模型与语音接口」配置个人配音大模型'),
          ),
        ),
      ],
    );
  }

  Widget _buildAccountSecurityCard(
    BuildContext context,
    TavernThemeTokens tokens,
    UiPreferences prefs,
    TavernUser? user,
  ) {
    return _SettingsGroupCard(
      title: '帮助、账号与安全',
      blur: prefs.glassBlur,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.menu_book_rounded, color: tokens.accent),
          title: Text(
            '墨屿酒馆 · 新手指南与使用说明书',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.primaryText,
            ),
          ),
          subtitle: Text(
            '3 分钟快速开玩、角色卡/世界书防踩坑与省费 FAQ',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => context.push('/guide'),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.badge_outlined, color: tokens.accent),
          title: Text(
            '编辑旅人名片与 {{user}} 人设',
            style: TextStyle(fontSize: 14, color: tokens.primaryText),
          ),
          subtitle: Text(
            user?.nickname ?? '旅人',
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showUserProfileSheet(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(
            Icons.verified_user_outlined,
            color: user?.twoFactorEnabled == true
                ? const Color(0xFF10B981)
                : tokens.accent,
          ),
          title: Text(
            '双重验证 (2FA) 账号保护',
            style: TextStyle(fontSize: 14, color: tokens.primaryText),
          ),
          subtitle: Text(
            user?.twoFactorEnabled == true
                ? '已开启 TOTP 动态验证器保护'
                : '未开启 · 建议绑定验证器提升账号安全',
            style: TextStyle(
              fontSize: 12,
              color: user?.twoFactorEnabled == true
                  ? const Color(0xFF10B981)
                  : tokens.secondaryText,
            ),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showTwoFactorSettingsSheet(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.lock_reset_rounded, color: tokens.accent),
          title: Text(
            '修改登录密码',
            style: TextStyle(fontSize: 14, color: tokens.primaryText),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.secondaryText,
          ),
          onTap: () => showChangePasswordSheet(context),
        ),
        const Divider(height: 14),
        const PersonalBackupTile(),
        const Divider(height: 14),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(
            Icons.logout_rounded,
            color: Colors.redAccent,
          ),
          title: const Text(
            '退出当前账号',
            style: TextStyle(fontSize: 14, color: Colors.redAccent),
          ),
          onTap: () => ref.read(authControllerProvider.notifier).logout(),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final user = ref.watch(authControllerProvider).user;
    final isDesktop = isDesktopTavernLayout(context);

    if (isDesktop) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1200,
          stageKey: const Key('desktop_settings_stage'),
          title: '外观与全局设置',
          subtitle: '二次元主题装扮偏好 · 语音朗读习惯 · 对话排版与账号安全中心',
          glyph: TavernVectorGlyph.settings,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 左栏：应用更新/缓存 + 模型与语音接口快捷入口 + 朗读偏好 + 账号安全
                Expanded(
                  flex: 10,
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.only(right: 4, bottom: 20),
                    children: [
                      _buildUpdateAndCacheCard(tokens, prefs),
                      const SizedBox(height: 16),
                      _buildModelHubShortcutCard(context, tokens, prefs, user),
                      const SizedBox(height: 16),
                      _buildCharacterVoiceTtsCard(tokens, prefs),
                      const SizedBox(height: 16),
                      _buildAccountSecurityCard(context, tokens, prefs, user),
                    ],
                  ),
                ),
                const SizedBox(width: 20),
                // 右栏：2 列高颜值主题色标选择网格 + 自定义背景与排版微调
                Expanded(
                  flex: 11,
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.only(right: 4, bottom: 20),
                    children: [
                      _buildThemePreferenceCard(
                        context,
                        tokens,
                        prefs,
                        prefsNotifier,
                        user,
                        isDesktop: true,
                      ),
                      const SizedBox(height: 16),
                      _buildTypographyAndBackgroundCard(
                        context,
                        tokens,
                        prefs,
                        prefsNotifier,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
          onPressed: () => context.pop(),
        ),
        title: const Text(
          '外观与全局设置',
          style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700),
        ),
      ),
      body: TavernTabletContentConstraint(
        maxWidth: 740,
        horizontalPadding: 16,
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
          children: [
            _buildUpdateAndCacheCard(tokens, prefs),
            const SizedBox(height: 16),
            _buildModelHubShortcutCard(context, tokens, prefs, user),
            const SizedBox(height: 16),
            _buildCharacterVoiceTtsCard(tokens, prefs),
            const SizedBox(height: 16),
            _buildThemePreferenceCard(
              context,
              tokens,
              prefs,
              prefsNotifier,
              user,
              isDesktop: false,
            ),
            const SizedBox(height: 16),
            _buildTypographyAndBackgroundCard(
              context,
              tokens,
              prefs,
              prefsNotifier,
            ),
            const SizedBox(height: 16),
            _buildAccountSecurityCard(context, tokens, prefs, user),
          ],
        ),
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({
    required this.title,
    required this.blur,
    required this.children,
  });

  final String title;
  final double blur;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return RepaintBoundary(
      child: GlassSurface(
        enableBlur: false,
        color: tokens.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(tokens.isDark ? 0.18 : 0.045),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                  letterSpacing: 0.3,
                ),
              ),
              const SizedBox(height: 10),
              ...children,
            ],
          ),
        ),
    ),
    );
  }
}

class _SettingSlider extends StatelessWidget {
  const _SettingSlider({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.accent,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final Color accent;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              valueLabel,
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          activeColor: accent,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
