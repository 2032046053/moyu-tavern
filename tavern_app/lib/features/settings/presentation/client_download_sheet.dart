import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/android_update.dart'
    show ApkReleaseNotes, ReleaseNotesCard, formatApkSizeMb;
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/external_link_opener.dart';
import '../../../core/theme/tavern_theme.dart';
import 'update_changelog_sheet.dart';

const String _kGithubReleaseBase =
    'https://github.com/2032046053/moyu-tavern/releases/download/latest';

/// 墨屿酒馆全平台客户端下载中心（Windows 桌面原生端 + Android 签名 APK）
Future<void> showClientDownloadSheet(BuildContext context) async {
  final isWide = isTabletOrDesktopLayout(context);
  if (isWide) {
    await showDialog<void>(
      context: context,
      builder: (_) => const Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: _ClientDownloadPanel(asDialog: true),
      ),
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _ClientDownloadPanel(asDialog: false),
  );
}

class _ClientDownloadPanel extends StatefulWidget {
  const _ClientDownloadPanel({required this.asDialog});

  final bool asDialog;

  @override
  State<_ClientDownloadPanel> createState() => _ClientDownloadPanelState();
}

class _ClientDownloadPanelState extends State<_ClientDownloadPanel> {
  int? _winBuild;
  int? _winInstallerSize;
  int? _winPortableSize;
  String _winInstallerSha256 = '';
  String _winPortableSha256 = '';
  ApkReleaseNotes? _winNotes;
  int? _apkBuild;
  int? _apkSize;
  String _apkSha256 = '';
  ApkReleaseNotes? _apkNotes;
  bool _showLatestNotes = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadMetadata();
  }

  Future<void> _loadMetadata() async {
    try {
      final results = await Future.wait<Map<String, dynamic>?>([
        TavernApiClient.instance
            .getJson('/api/app/windows/latest')
            .then<Map<String, dynamic>?>((v) => v)
            .catchError((_) => null),
        TavernApiClient.instance
            .getJson('/api/app/android/latest')
            .then<Map<String, dynamic>?>((v) => v)
            .catchError((_) => null),
      ]);
      if (!mounted) return;
      final win = results[0];
      final apk = results[1];
      setState(() {
        _loading = false;
        if (win != null && win['build'] is int) {
          _winBuild = win['build'] as int;
          _winInstallerSize = (win['installerSize'] as num?)?.toInt();
          _winPortableSize = (win['portableSize'] as num?)?.toInt();
          _winInstallerSha256 = (win['installerSha256'] ?? '').toString().trim();
          _winPortableSha256 = (win['portableSha256'] ?? '').toString().trim();
          _winNotes = ApkReleaseNotes.tryParse(win['notes']);
        }
        if (apk != null && apk['build'] is int) {
          _apkBuild = apk['build'] as int;
          _apkSize = (apk['size'] as num?)?.toInt();
          _apkSha256 = (apk['sha256'] ?? '').toString().trim();
          _apkNotes = ApkReleaseNotes.tryParse(apk['notes']);
        }
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _serverDownloadUrl(String path) {
    final base = TavernApiClient.instance.baseUrl.replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return 'https://tavern.moyubooks.icu$path';
    return '$base$path';
  }

  Future<void> _triggerDownload(String url, String label) async {
    final ok = await openExternalDownloadUrl(url);
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已开始下载 $label'),
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已复制 $label 下载链接，请粘贴到浏览器下载'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _copyLink(String url, String label) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制 $label 下载地址'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final winDirectUrl = _serverDownloadUrl('/downloads/MoyuTavern-Setup-win64.exe');
    final winGithubUrl = '$_kGithubReleaseBase/MoyuTavern-Setup-win64.exe';
    final winPortDirectUrl =
        _serverDownloadUrl('/downloads/MoyuTavern-win64-portable.zip');
    final winPortGithubUrl =
        '$_kGithubReleaseBase/MoyuTavern-win64-portable.zip';
    final apkDirectUrl = _serverDownloadUrl('/downloads/moyu-tavern-latest.apk');
    final apkGithubUrl = '$_kGithubReleaseBase/moyu-tavern-latest.apk';

    final body = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: widget.asDialog ? 560 : double.infinity,
        maxHeight: MediaQuery.sizeOf(context).height * 0.84,
      ),
      child: Material(
        key: const Key('client_download_sheet_panel'),
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: widget.asDialog
              ? BorderRadius.circular(24)
              : const BorderRadius.vertical(top: Radius.circular(24)),
          side: BorderSide(color: tokens.glassBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [tokens.accent, tokens.secondaryAccent],
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Center(
                        child: TavernVectorIcon(
                          TavernVectorGlyph.download,
                          size: 19,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '墨屿酒馆 · 官方原生客户端',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '多端云同步同一账号 · 硬件解码 2K 动态立绘更丝滑',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _DownloadCard(
                  key: const Key('download_card_windows_installer'),
                  tokens: tokens,
                  badge: _winBuild != null
                      ? 'Windows · Build #$_winBuild'
                      : 'Windows 10/11 64位',
                  badgeColor: const Color(0xFF0EA5E9),
                  title: 'Windows 桌面安装版（推荐）',
                  subtitle:
                      '原生 GPU 渲染 + libmpv 硬解 2K 动态立绘 + 本地磁盘缓存秒播 + F11 真全屏剧场'
                      '${_winInstallerSize != null && _winInstallerSize! > 0 ? ' · ${formatApkSizeMb(_winInstallerSize!)}' : ''}',
                  primaryLabel: '下载安装版 (.exe)',
                  onPrimary: () =>
                      _triggerDownload(winDirectUrl, 'Windows 安装版'),
                  secondaryLabel: 'GitHub 备用链',
                  onSecondary: () =>
                      _triggerDownload(winGithubUrl, 'Windows 安装版（GitHub）'),
                  onCopy: () => _copyLink(winDirectUrl, 'Windows 安装版'),
                  sha256: _winInstallerSha256,
                  onCopySha256: _winInstallerSha256.isNotEmpty
                      ? () => _copyLink(_winInstallerSha256, 'Windows 安装版 SHA-256 校验码')
                      : null,
                ),
                const SizedBox(height: 10),
                _DownloadCard(
                  key: const Key('download_card_windows_portable'),
                  tokens: tokens,
                  badge: '免安装绿色版',
                  badgeColor: const Color(0xFF8B5CF6),
                  title: 'Windows 绿色便携版 (.zip)',
                  subtitle:
                      '解压即可直接运行 tavern_app.exe，适合随身 U 盘或免安装体验'
                      '${_winPortableSize != null && _winPortableSize! > 0 ? ' · ${formatApkSizeMb(_winPortableSize!)}' : ''}',
                  primaryLabel: '下载便携版 (.zip)',
                  onPrimary: () =>
                      _triggerDownload(winPortDirectUrl, 'Windows 便携版'),
                  secondaryLabel: 'GitHub 备用链',
                  onSecondary: () => _triggerDownload(
                    winPortGithubUrl,
                    'Windows 便携版（GitHub）',
                  ),
                  onCopy: () => _copyLink(winPortDirectUrl, 'Windows 便携版'),
                  sha256: _winPortableSha256,
                  onCopySha256: _winPortableSha256.isNotEmpty
                      ? () => _copyLink(_winPortableSha256, 'Windows 便携版 SHA-256 校验码')
                      : null,
                ),
                const SizedBox(height: 10),
                _DownloadCard(
                  key: const Key('download_card_android_apk'),
                  tokens: tokens,
                  badge: _apkBuild != null
                      ? 'Android · Build #$_apkBuild'
                      : 'Android 正式签名版',
                  badgeColor: const Color(0xFF10B981),
                  title: 'Android 安卓手机客户端 (.apk)',
                  subtitle:
                      '原生沉浸竖屏布局 + 真 Live2D 与循环立绘 + 后台通知栏静默覆盖更新'
                      '${_apkSize != null && _apkSize! > 0 ? ' · ${formatApkSizeMb(_apkSize!)}' : ''}',
                  primaryLabel: '下载安卓 APK',
                  onPrimary: () =>
                      _triggerDownload(apkDirectUrl, 'Android 安装包'),
                  secondaryLabel: 'GitHub 备用链',
                  onSecondary: () =>
                      _triggerDownload(apkGithubUrl, 'Android 安装包（GitHub）'),
                  onCopy: () => _copyLink(apkDirectUrl, 'Android 安装包'),
                  sha256: _apkSha256,
                  onCopySha256: _apkSha256.isNotEmpty
                      ? () => _copyLink(_apkSha256, 'Android 安装包 SHA-256 校验码')
                      : null,
                ),
                if ((_winNotes != null && !_winNotes!.isEmpty) ||
                    (_apkNotes != null && !_apkNotes!.isEmpty)) ...[
                  const SizedBox(height: 12),
                  InkWell(
                    key: const Key('download_sheet_notes_toggle'),
                    borderRadius: BorderRadius.circular(14),
                    onTap: () =>
                        setState(() => _showLatestNotes = !_showLatestNotes),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.10),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: tokens.accent.withOpacityCompat(0.28),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.campaign_rounded,
                            size: 16,
                            color: tokens.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '查看最新正式版更新公告${(_winBuild ?? _apkBuild) != null ? ' (Build #${_winBuild ?? _apkBuild})' : ''}',
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          Icon(
                            _showLatestNotes
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: tokens.secondaryText,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_showLatestNotes) ...[
                    const SizedBox(height: 8),
                    ReleaseNotesCard(notes: _winNotes ?? _apkNotes),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        key: const Key('download_sheet_full_changelog_btn'),
                        onPressed: () => showAppChangelogSheet(context),
                        icon: const Icon(Icons.history_rounded, size: 15),
                        label: const Text(
                          '查看完整双端更新日志',
                          style: TextStyle(fontSize: 12.2),
                        ),
                      ),
                    ),
                  ],
                ],
                if (_loading)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      '正在同步最新版本信息…',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    return body;
  }
}

class _DownloadCard extends StatelessWidget {
  const _DownloadCard({
    super.key,
    required this.tokens,
    required this.badge,
    required this.badgeColor,
    required this.title,
    required this.subtitle,
    required this.primaryLabel,
    required this.onPrimary,
    required this.secondaryLabel,
    required this.onSecondary,
    required this.onCopy,
    this.sha256 = '',
    this.onCopySha256,
  });

  final TavernThemeTokens tokens;
  final String badge;
  final Color badgeColor;
  final String title;
  final String subtitle;
  final String primaryLabel;
  final VoidCallback onPrimary;
  final String secondaryLabel;
  final VoidCallback onSecondary;
  final VoidCallback onCopy;
  final String sha256;
  final VoidCallback? onCopySha256;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: tokens.surfaceGlass.withOpacityCompat(tokens.isDark ? 0.52 : 0.78),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: tokens.glassBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: tokens.primaryText,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor.withOpacityCompat(0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: badgeColor.withOpacityCompat(0.45),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      fontSize: 11.6,
                      fontWeight: FontWeight.w700,
                      color: badgeColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 12.6,
                height: 1.45,
                color: tokens.secondaryText,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 8,
                    ),
                  ),
                  onPressed: onPrimary,
                  icon: const TavernVectorIcon(
                    TavernVectorGlyph.download,
                    size: 14,
                    color: Colors.white,
                  ),
                  label: Text(
                    primaryLabel,
                    style: const TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
                  ),
                  onPressed: onSecondary,
                  child: Text(
                    secondaryLabel,
                    style: const TextStyle(fontSize: 12.6),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                  ),
                  onPressed: onCopy,
                  child: const Text(
                    '复制链接',
                    style: TextStyle(fontSize: 12.6),
                  ),
                ),
                if (sha256.length >= 12 && onCopySha256 != null)
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 8,
                      ),
                    ),
                    onPressed: onCopySha256,
                    child: Text(
                      'SHA-256: ${sha256.substring(0, 8)}…',
                      style: TextStyle(
                        fontSize: 11.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
