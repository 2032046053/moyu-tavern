import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/android_update.dart' show formatApkSizeMb;
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/external_link_opener.dart';
import '../../../core/theme/tavern_theme.dart';

const String _kGithubReleaseBase =
    'https://github.com/2032046053/moyu-tavern/releases/download/latest';

/// 墨屿酒馆全平台客户端下载中心（Windows 桌面原生端 + Android 签名 APK）
Future<void> showClientDownloadSheet(BuildContext context) async {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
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
  int? _apkBuild;
  int? _apkSize;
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
        }
        if (apk != null && apk['build'] is int) {
          _apkBuild = apk['build'] as int;
          _apkSize = (apk['size'] as num?)?.toInt();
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
                ),
                if (_loading)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      '正在同步最新版本信息…',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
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
                      fontSize: 10.5,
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
                fontSize: 11.8,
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
                    style: const TextStyle(fontSize: 11.8),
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
                    style: TextStyle(fontSize: 11.8),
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
