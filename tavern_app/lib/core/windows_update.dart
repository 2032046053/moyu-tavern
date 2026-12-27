import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'android_update.dart'
    show
        ApkReleaseNotes,
        ReleaseNotesCard,
        formatApkDownloadSpeed,
        formatApkSizeMb,
        formatUpdateEta,
        updateNavigatorKey;
import 'network/tavern_api_client.dart';
import 'platform/external_link_opener.dart';
import 'platform/windows_installer.dart';

/// 编译期由 GitHub Actions `--dart-define=MOYU_BUILD_NUMBER=...` 注入的 Windows 构建号
const int kWindowsBuildNumber = int.fromEnvironment(
  'MOYU_BUILD_NUMBER',
  defaultValue: 0,
);

const String _kWinSkippedBuildPrefKey = 'moyu_win_skipped_update_build';
const String _kWinLastSeenBuildPrefKey = 'moyu_win_last_seen_build';

/// 启动安装器退出前执行的清理钩子（停止音频/释放本机订阅子进程文件锁，防止覆盖升级报 Code 5）
Future<void> Function()? onBeforeWindowsInstallerExit;

bool get supportsWindowsUpdate =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

class WindowsReleaseInfo {
  const WindowsReleaseInfo({
    required this.build,
    required this.installerSize,
    required this.installerSha256,
    required this.installerUrl,
    this.githubInstallerUrl = '',
    this.notifyAuto = true,
    this.notes,
  });

  final int build;
  final int installerSize;
  final String installerSha256;
  final String installerUrl;
  final String githubInstallerUrl;
  /// 服务端控制是否允许启动静默自动弹窗（纯移动端/平板改动时可设为 false，不打扰桌面端用户）
  final bool notifyAuto;
  final ApkReleaseNotes? notes;

  static WindowsReleaseInfo? tryParse(Map<String, dynamic> json) {
    if (json['available'] != true) return null;
    final build = json['build'];
    final size = json['installerSize'];
    final hash = json['installerSha256'];
    final url = (json['installerUrl'] ?? json['directInstallerUrl'] ?? '')
        .toString()
        .trim();
    if (build is! int ||
        build <= 0 ||
        size is! int ||
        size <= 0 ||
        hash is! String ||
        hash.length != 64 ||
        url.isEmpty) {
      return null;
    }
    return WindowsReleaseInfo(
      build: build,
      installerSize: size,
      installerSha256: hash,
      installerUrl: url,
      githubInstallerUrl: (json['githubInstallerUrl'] ?? '').toString().trim(),
      notifyAuto: json['notifyAuto'] != false,
      notes: ApkReleaseNotes.tryParse(json['notes']),
    );
  }
}

/// 纯函数：判断 Windows 桌面端启动静默检查是否应当弹窗提醒
bool shouldPromptWindowsAutoUpdate({
  required int currentBuild,
  required WindowsReleaseInfo latest,
  required int skippedBuild,
}) {
  if (currentBuild <= 0 || latest.build <= currentBuild) return false;
  if (!latest.notifyAuto) return false;
  if (skippedBuild >= latest.build) return false;
  return true;
}

Future<int> getSkippedWindowsUpdateBuild() async {
  try {
    final sp = await SharedPreferences.getInstance();
    return sp.getInt(_kWinSkippedBuildPrefKey) ?? 0;
  } catch (_) {
    return 0;
  }
}

Future<void> setSkippedWindowsUpdateBuild(int build) async {
  try {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(_kWinSkippedBuildPrefKey, build);
  } catch (_) {}
}

Future<void> clearSkippedWindowsUpdateBuild() async {
  try {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_kWinSkippedBuildPrefKey);
  } catch (_) {}
}

/// 升级后首次启动新版时记录当前构建号；若较上次记录版本号递增则提示「已升级至 Build #X」
Future<bool> notifyIfJustUpgradedWindowsBuild({
  int currentBuild = kWindowsBuildNumber,
  VoidCallback? onViewChangelog,
}) async {
  if (currentBuild <= 0) return false;
  try {
    final sp = await SharedPreferences.getInstance();
    final prev = sp.getInt(_kWinLastSeenBuildPrefKey) ?? 0;
    await sp.setInt(_kWinLastSeenBuildPrefKey, currentBuild);
    if (prev > 0 && currentBuild > prev) {
      final ctx = updateNavigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        ScaffoldMessenger.maybeOf(ctx)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 6),
              persist: false,
              content: Text('🎉 已完成升级至 Windows 桌面版 Build #$currentBuild'),
              action: onViewChangelog != null
                  ? SnackBarAction(
                      label: '查看更新内容',
                      onPressed: onViewChangelog,
                    )
                  : null,
            ),
          );
      }
      return true;
    }
  } catch (_) {}
  return false;
}

enum WindowsUpdateStage {
  idle,
  checking,
  downloading,
  retrying,
  verifying,
  readyToInstall,
  failed,
}

class WindowsUpdateProgress {
  const WindowsUpdateProgress({
    this.stage = WindowsUpdateStage.idle,
    this.release,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.bytesPerSecond = 0,
    this.retryAttempt = 0,
    this.maxRetries = 4,
    this.resumable = false,
    this.installerPath,
    this.errorMessage,
  });

  final WindowsUpdateStage stage;
  final WindowsReleaseInfo? release;
  final int downloadedBytes;
  final int totalBytes;
  final int bytesPerSecond;
  final int retryAttempt;
  final int maxRetries;
  final bool resumable;
  final String? installerPath;
  final String? errorMessage;

  bool get isBusy =>
      stage == WindowsUpdateStage.checking ||
      stage == WindowsUpdateStage.downloading ||
      stage == WindowsUpdateStage.retrying ||
      stage == WindowsUpdateStage.verifying;

  bool get isActiveTransfer =>
      stage == WindowsUpdateStage.downloading ||
      stage == WindowsUpdateStage.retrying ||
      stage == WindowsUpdateStage.verifying;

  double? get fraction {
    if (stage == WindowsUpdateStage.verifying) return null;
    final showBar = stage == WindowsUpdateStage.downloading ||
        stage == WindowsUpdateStage.retrying ||
        (stage == WindowsUpdateStage.failed && downloadedBytes > 0);
    if (!showBar || totalBytes <= 0) {
      return null;
    }
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }

  int? get percentInt {
    final f = fraction;
    if (f == null) return null;
    return (f * 100).round().clamp(0, 100);
  }

  String get etaText {
    if (stage != WindowsUpdateStage.downloading) return '';
    final total = totalBytes > 0 ? totalBytes : (release?.installerSize ?? 0);
    return formatUpdateEta(total - downloadedBytes, bytesPerSecond);
  }

  String get summary {
    final total = totalBytes > 0 ? totalBytes : (release?.installerSize ?? 0);
    final eta = etaText;
    return switch (stage) {
      WindowsUpdateStage.checking => '正在检查桌面端新版本…',
      WindowsUpdateStage.downloading =>
        '后台下载中 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)} · ${formatApkDownloadSpeed(bytesPerSecond)}${eta.isNotEmpty ? ' · $eta' : ''}',
      WindowsUpdateStage.retrying =>
        '网络波动，已保留 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)}，正在自动断点续传 (${retryAttempt > 0 ? retryAttempt : 1}/$maxRetries)…',
      WindowsUpdateStage.verifying =>
        '正在校验安装包 SHA-256 完整性（${formatApkSizeMb(total)}）…',
      WindowsUpdateStage.readyToInstall =>
        '新版 Build #${release?.build ?? ''} 已就绪，点击立即安装升级',
      WindowsUpdateStage.failed => resumable && downloadedBytes > 0
          ? '已保存 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)} · 传输中断，点击继续续传'
          : (errorMessage ?? '桌面端更新检查失败'),
      WindowsUpdateStage.idle => kWindowsBuildNumber > 0
          ? '当前版本 Build #$kWindowsBuildNumber · 点击检查更新'
          : '开发调试版 · 点击检查正式版更新',
    };
  }
}

final ValueNotifier<WindowsUpdateProgress> windowsUpdateProgress =
    ValueNotifier<WindowsUpdateProgress>(const WindowsUpdateProgress());

bool _winAutoChecked = false;
bool _winDialogOpen = false;
DateTime? _lastWinCheck;
WindowsDownloadCancelToken? _activeWinCancelToken;

@visibleForTesting
void debugResetWindowsUpdateState() {
  _activeWinCancelToken?.cancel();
  _activeWinCancelToken = null;
  _winAutoChecked = false;
  _winDialogOpen = false;
  _lastWinCheck = null;
  windowsUpdateProgress.value = const WindowsUpdateProgress();
}

void cancelWindowsBackgroundDownload() {
  _activeWinCancelToken?.cancel();
}

/// 展示 Windows 桌面端后台下载实时进度与暂停控制框（随时可收起，不打断游玩）
Future<void> showWindowsDownloadProgressDialog() async {
  final ctx = updateNavigatorKey.currentContext;
  if (ctx == null || !ctx.mounted || _winDialogOpen) return;
  _winDialogOpen = true;
  try {
    await showDialog<void>(
      context: ctx,
      barrierDismissible: true,
      builder: (_) => const _WindowsDownloadProgressDialog(),
    );
  } finally {
    _winDialogOpen = false;
  }
}

String _resolveFullUrl(String raw) {
  final clean = raw.trim();
  if (clean.startsWith('http://') || clean.startsWith('https://')) {
    return clean;
  }
  final base = TavernApiClient.instance.baseUrl.replaceAll(RegExp(r'/+$'), '');
  return '$base$clean';
}

/// 静默或手动检查 Windows 客户端更新（支持 1 小时节流复查、本地已下载包秒装与断点识别）
Future<void> checkWindowsUpdate({bool manual = false}) async {
  if (!supportsWindowsUpdate) return;
  final current = windowsUpdateProgress.value;
  if (current.isBusy) {
    if (manual && current.isActiveTransfer) {
      unawaited(showWindowsDownloadProgressDialog());
    }
    return;
  }
  final now = DateTime.now();
  if (!manual &&
      _winAutoChecked &&
      _lastWinCheck != null &&
      now.difference(_lastWinCheck!) < const Duration(hours: 1)) {
    return;
  }
  if (!manual) _winAutoChecked = true;
  _lastWinCheck = now;

  if (manual) {
    windowsUpdateProgress.value =
        const WindowsUpdateProgress(stage: WindowsUpdateStage.checking);
  }

  try {
    final raw = await TavernApiClient.instance.getJson('/api/app/windows/latest');
    final latest = WindowsReleaseInfo.tryParse(raw);
    if (latest == null) {
      windowsUpdateProgress.value = const WindowsUpdateProgress();
      if (manual) {
        _showSnack('云端尚未发布新版 Windows 安装包，请稍后再试');
      }
      return;
    }

    final hasNewer =
        kWindowsBuildNumber > 0 && latest.build > kWindowsBuildNumber;
    if (!hasNewer) {
      windowsUpdateProgress.value = const WindowsUpdateProgress();
      if (manual) {
        _showSnack(
          kWindowsBuildNumber > 0
              ? '当前已是最新 Windows 桌面正式版（Build #$kWindowsBuildNumber）'
              : '云端最新 Windows 正式版为 Build #${latest.build}（可在下载中心获取）',
        );
      }
      return;
    }

    // 1) 若同版本已在内存中或磁盘上完整下载并校验通过，直接秒弹安装提示，绝不重复下载
    if (current.stage == WindowsUpdateStage.readyToInstall &&
        current.release?.build == latest.build &&
        current.release?.installerSha256 == latest.installerSha256 &&
        (current.installerPath?.isNotEmpty ?? false)) {
      windowsUpdateProgress.value = current;
      _promptInstallReadyWindowsUpdate();
      return;
    }

    if (!manual) {
      final skippedBuild = await getSkippedWindowsUpdateBuild();
      if (!shouldPromptWindowsAutoUpdate(
        currentBuild: kWindowsBuildNumber,
        latest: latest,
        skippedBuild: skippedBuild,
      )) {
        windowsUpdateProgress.value = const WindowsUpdateProgress();
        return;
      }
    }

    final cachedReadyPath = await getCachedReadyWindowsInstallerPath(
      build: latest.build,
      expectedSize: latest.installerSize,
      expectedSha256: latest.installerSha256,
    );
    if (cachedReadyPath != null && cachedReadyPath.isNotEmpty) {
      windowsUpdateProgress.value = WindowsUpdateProgress(
        stage: WindowsUpdateStage.readyToInstall,
        release: latest,
        downloadedBytes: latest.installerSize,
        totalBytes: latest.installerSize,
        installerPath: cachedReadyPath,
      );
      _promptInstallReadyWindowsUpdate();
      return;
    }

    final partialBytes = await getPartialWindowsInstallerBytes(
      build: latest.build,
      expectedSize: latest.installerSize,
      expectedSha256: latest.installerSha256,
    );
    final resumed =
        (partialBytes > 0 && partialBytes < latest.installerSize) ? partialBytes : 0;

    windowsUpdateProgress.value = WindowsUpdateProgress(
      stage: resumed > 0 ? WindowsUpdateStage.failed : WindowsUpdateStage.idle,
      release: latest,
      downloadedBytes: resumed,
      totalBytes: latest.installerSize,
      resumable: resumed > 0,
    );
    _showWindowsUpdateDialog(latest, resumedBytes: resumed);
  } catch (_) {
    windowsUpdateProgress.value =
        current.stage == WindowsUpdateStage.readyToInstall
            ? current
            : const WindowsUpdateProgress();
    if (manual) {
      _showSnack('检查更新失败，请检查网络连接后重试');
    }
  }
}

Future<void> startWindowsBackgroundDownload(WindowsReleaseInfo release) async {
  final cur = windowsUpdateProgress.value;
  if (cur.isActiveTransfer) {
    return;
  }
  unawaited(clearSkippedWindowsUpdateBuild());

  var initialBytes = (cur.release?.build == release.build &&
          cur.release?.installerSha256 == release.installerSha256 &&
          cur.downloadedBytes > 0 &&
          cur.downloadedBytes < release.installerSize)
      ? cur.downloadedBytes
      : 0;
  if (initialBytes == 0) {
    final diskBytes = await getPartialWindowsInstallerBytes(
      build: release.build,
      expectedSize: release.installerSize,
      expectedSha256: release.installerSha256,
    );
    if (diskBytes > 0 && diskBytes < release.installerSize) {
      initialBytes = diskBytes;
    }
  }

  final cancelToken = WindowsDownloadCancelToken();
  _activeWinCancelToken = cancelToken;

  windowsUpdateProgress.value = WindowsUpdateProgress(
    stage: WindowsUpdateStage.downloading,
    release: release,
    downloadedBytes: initialBytes,
    totalBytes: release.installerSize,
    resumable: initialBytes > 0,
  );
  _showSnack(
    initialBytes > 0
        ? '正在从断点（${formatApkSizeMb(initialBytes)} / ${formatApkSizeMb(release.installerSize)}）继续后台下载 Windows 新版 Build #${release.build}'
        : '已开始后台下载 Windows 新版（Build #${release.build}，支持断点续传），不影响正常游玩',
  );

  final urls = <String>[
    _resolveFullUrl(release.installerUrl),
    if (release.githubInstallerUrl.trim().isNotEmpty)
      release.githubInstallerUrl.trim(),
  ];

  final outcome = await downloadWindowsInstallerToTemp(
    urls: urls,
    build: release.build,
    expectedSize: release.installerSize,
    expectedSha256: release.installerSha256,
    cancelToken: cancelToken,
    onProgress: (dl, total, bps) {
      windowsUpdateProgress.value = WindowsUpdateProgress(
        stage: WindowsUpdateStage.downloading,
        release: release,
        downloadedBytes: dl,
        totalBytes: total > 0 ? total : release.installerSize,
        bytesPerSecond: bps,
        resumable: dl > 0 && dl < (total > 0 ? total : release.installerSize),
      );
    },
    onRetry: (attempt, maxRetries, dl, total) {
      windowsUpdateProgress.value = WindowsUpdateProgress(
        stage: WindowsUpdateStage.retrying,
        release: release,
        downloadedBytes: dl,
        totalBytes: total > 0 ? total : release.installerSize,
        bytesPerSecond: 0,
        retryAttempt: attempt,
        maxRetries: maxRetries,
        resumable: dl > 0,
      );
    },
    onVerifying: () {
      windowsUpdateProgress.value = WindowsUpdateProgress(
        stage: WindowsUpdateStage.verifying,
        release: release,
        downloadedBytes: release.installerSize,
        totalBytes: release.installerSize,
        bytesPerSecond: 0,
        resumable: false,
      );
    },
  );
  if (identical(_activeWinCancelToken, cancelToken)) {
    _activeWinCancelToken = null;
  }

  if (!outcome.isSuccess) {
    final savedBytes = outcome.downloadedBytes;
    final canResume = outcome.resumable && savedBytes > 0;
    windowsUpdateProgress.value = WindowsUpdateProgress(
      stage: WindowsUpdateStage.failed,
      release: release,
      downloadedBytes: savedBytes,
      totalBytes: outcome.totalBytes > 0
          ? outcome.totalBytes
          : release.installerSize,
      resumable: canResume,
      errorMessage: outcome.errorMessage ??
          (canResume
              ? '传输中断（已保存 ${formatApkSizeMb(savedBytes)}），点击继续续传'
              : '安装包下载失败，请重试或手动下载'),
    );
    _showWindowsFailureSnack(
      canResume
          ? 'Windows 更新传输中断，已保存 ${formatApkSizeMb(savedBytes)} 进度'
          : (outcome.cancelled
              ? '已暂停 Windows 新版下载'
              : 'Windows 新版下载失败，请在设置中重试'),
      release,
      canResume: canResume,
    );
    return;
  }

  windowsUpdateProgress.value = WindowsUpdateProgress(
    stage: WindowsUpdateStage.readyToInstall,
    release: release,
    downloadedBytes: release.installerSize,
    totalBytes: release.installerSize,
    installerPath: outcome.savedPath,
  );
  _promptInstallReadyWindowsUpdate();
}

void _showWindowsFailureSnack(
  String text,
  WindowsReleaseInfo release, {
  required bool canResume,
}) {
  final ctx = updateNavigatorKey.currentContext;
  if (ctx == null) return;
  ScaffoldMessenger.maybeOf(ctx)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 5),
        persist: false,
        showCloseIcon: true,
        content: Text(text),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: canResume ? '继续下载' : '重试',
          onPressed: () {
            unawaited(startWindowsBackgroundDownload(release));
          },
        ),
      ),
    );
}

Future<void> promptInstallDownloadedWindowsUpdate() async {
  final p = windowsUpdateProgress.value.installerPath;
  if (p == null || p.isEmpty) return;
  try {
    await onBeforeWindowsInstallerExit
        ?.call()
        .timeout(const Duration(milliseconds: 600));
  } catch (_) {}
  final ok = await launchWindowsInstallerAndExit(p);
  if (!ok) {
    _showSnack('无法启动安装程序，请手动从下载中心安装');
  }
}

void _promptInstallReadyWindowsUpdate() {
  final ctx = updateNavigatorKey.currentContext;
  final prog = windowsUpdateProgress.value;
  if (ctx == null || prog.installerPath == null || _winDialogOpen) return;
  _winDialogOpen = true;
  showDialog<void>(
    context: ctx,
    builder: (dialogCtx) => AlertDialog(
      title: Text('新版 Build #${prog.release?.build ?? ''} 已下载完毕'),
      content: const Text(
        '墨屿酒馆桌面端安装包已下载并校验通过。点击「立即安装」将自动完成静默覆盖升级并重启客户端。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogCtx).pop(),
          child: const Text('稍后安装'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(dialogCtx).pop();
            promptInstallDownloadedWindowsUpdate();
          },
          child: const Text('立即安装'),
        ),
      ],
    ),
  ).whenComplete(() => _winDialogOpen = false);
}

/// 构建 Windows 桌面端专属更新对话框（标题固定明确标示 Windows 桌面端，支持断点续传识别与「跳过此版本」记忆）
@visibleForTesting
Widget buildWindowsUpdateDialog(
  BuildContext dialogCtx,
  WindowsReleaseInfo release, {
  int currentBuild = kWindowsBuildNumber,
  int resumedBytes = 0,
}) {
  final notes = release.notes;
  final currentLabel =
      currentBuild > 0 ? '当前 Build #$currentBuild · ' : '';
  return AlertDialog(
    title: Row(
      children: [
        Icon(
          Icons.desktop_windows_rounded,
          color: Theme.of(dialogCtx).colorScheme.primary,
          size: 22,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '发现 Windows 桌面端新版本（Build #${release.build}）',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
        ),
      ],
    ),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440, maxHeight: 380),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$currentLabel安装包大小：${formatApkSizeMb(release.installerSize)} · 支持后台断点续传与免管理员静默升级',
              style: const TextStyle(fontSize: 12.2),
            ),
            if (resumedBytes > 0) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: Theme.of(dialogCtx)
                      .colorScheme
                      .primary
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '⚡ 检测到本地已保留 ${formatApkSizeMb(resumedBytes)} 断点进度，点击「继续下载更新」直接接力续传。',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(dialogCtx).colorScheme.primary,
                  ),
                ),
              ),
            ],
            if (notes != null && !notes.isEmpty) ...[
              const SizedBox(height: 10),
              ReleaseNotesCard(notes: notes),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        key: const Key('win_update_skip_build_btn'),
        onPressed: () async {
          await setSkippedWindowsUpdateBuild(release.build);
          if (dialogCtx.mounted) {
            Navigator.of(dialogCtx).pop();
          }
          _showSnack('已跳过桌面端 Build #${release.build}，后续仍可在设置中手动检查更新');
        },
        child: const Text('跳过此版本'),
      ),
      TextButton(
        onPressed: () => Navigator.of(dialogCtx).pop(),
        child: const Text('稍后再说'),
      ),
      TextButton(
        onPressed: () {
          Navigator.of(dialogCtx).pop();
          openExternalDownloadUrl(_resolveFullUrl(release.installerUrl));
        },
        child: const Text('浏览器下载'),
      ),
      FilledButton(
        onPressed: () {
          Navigator.of(dialogCtx).pop();
          startWindowsBackgroundDownload(release);
        },
        child: Text(resumedBytes > 0 ? '继续下载更新' : '后台下载更新'),
      ),
    ],
  );
}

class _WindowsDownloadProgressDialog extends StatelessWidget {
  const _WindowsDownloadProgressDialog();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<WindowsUpdateProgress>(
      valueListenable: windowsUpdateProgress,
      builder: (context, progress, _) {
        final buildNum = progress.release?.build ?? 0;
        final pct = progress.percentInt;
        final notes = progress.release?.notes;
        final isReady = progress.stage == WindowsUpdateStage.readyToInstall;
        final isVerifying = progress.stage == WindowsUpdateStage.verifying;
        return AlertDialog(
          key: const Key('windows_download_progress_dialog'),
          title: Row(
            children: [
              Icon(
                isReady
                    ? Icons.verified_rounded
                    : Icons.downloading_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isReady
                      ? '桌面端新版 Build #$buildNum 已就绪'
                      : '后台下载桌面端更新 · Build #$buildNum',
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (pct != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$pct%',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                    ),
                  ),
                ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420, maxHeight: 340),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: isReady ? 1.0 : progress.fraction,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    progress.summary,
                    style: const TextStyle(
                      fontSize: 12.8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isVerifying
                        ? '正在核对 SHA-256 哈希签名，校验完成后自动弹出安装提示。'
                        : '下载在后台静默进行并实时保留断点，可随时收起继续游玩或点击暂停。',
                    style: const TextStyle(fontSize: 12, height: 1.4),
                  ),
                  if (notes != null && !notes.isEmpty) ...[
                    const SizedBox(height: 10),
                    ReleaseNotesCard(notes: notes),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (progress.isActiveTransfer && !isVerifying)
              TextButton(
                key: const Key('windows_pause_download_btn'),
                onPressed: () {
                  cancelWindowsBackgroundDownload();
                  Navigator.of(context).pop();
                },
                child: const Text('暂停下载（保留断点）'),
              ),
            if (isReady)
              FilledButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  promptInstallDownloadedWindowsUpdate();
                },
                child: const Text('立即安装'),
              )
            else
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('继续后台下载'),
              ),
          ],
        );
      },
    );
  }
}

void _showWindowsUpdateDialog(
  WindowsReleaseInfo release, {
  int resumedBytes = 0,
}) {
  final ctx = updateNavigatorKey.currentContext;
  if (ctx == null || _winDialogOpen) return;
  _winDialogOpen = true;
  showDialog<void>(
    context: ctx,
    builder: (dialogCtx) => buildWindowsUpdateDialog(
      dialogCtx,
      release,
      resumedBytes: resumedBytes,
    ),
  ).whenComplete(() => _winDialogOpen = false);
}

void _showSnack(String msg) {
  final ctx = updateNavigatorKey.currentContext;
  if (ctx == null) return;
  ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
    SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
  );
}
