import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'android_update.dart'
    show
        ApkReleaseNotes,
        formatApkDownloadSpeed,
        formatApkSizeMb,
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

enum WindowsUpdateStage {
  idle,
  checking,
  downloading,
  retrying,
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
      stage == WindowsUpdateStage.retrying;

  double? get fraction {
    final showBar = stage == WindowsUpdateStage.downloading ||
        stage == WindowsUpdateStage.retrying ||
        (stage == WindowsUpdateStage.failed && downloadedBytes > 0);
    if (!showBar || totalBytes <= 0) {
      return null;
    }
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }

  String get summary {
    final total = totalBytes > 0 ? totalBytes : (release?.installerSize ?? 0);
    return switch (stage) {
      WindowsUpdateStage.checking => '正在检查桌面端新版本…',
      WindowsUpdateStage.downloading =>
        '后台下载中 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)} · ${formatApkDownloadSpeed(bytesPerSecond)}',
      WindowsUpdateStage.retrying =>
        '网络波动，已保留 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)}，正在自动断点续传 (${retryAttempt > 0 ? retryAttempt : 1}/$maxRetries)…',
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
WindowsDownloadCancelToken? _activeWinCancelToken;

@visibleForTesting
void debugResetWindowsUpdateState() {
  _activeWinCancelToken?.cancel();
  _activeWinCancelToken = null;
  _winAutoChecked = false;
  _winDialogOpen = false;
  windowsUpdateProgress.value = const WindowsUpdateProgress();
}

void cancelWindowsBackgroundDownload() {
  _activeWinCancelToken?.cancel();
}

String _resolveFullUrl(String raw) {
  final clean = raw.trim();
  if (clean.startsWith('http://') || clean.startsWith('https://')) {
    return clean;
  }
  final base = TavernApiClient.instance.baseUrl.replaceAll(RegExp(r'/+$'), '');
  return '$base$clean';
}

/// 静默或手动检查 Windows 客户端更新
Future<void> checkWindowsUpdate({bool manual = false}) async {
  if (!supportsWindowsUpdate) return;
  if (!manual && _winAutoChecked) return;
  if (windowsUpdateProgress.value.isBusy) return;
  if (!manual) _winAutoChecked = true;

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

    windowsUpdateProgress.value = WindowsUpdateProgress(
      stage: WindowsUpdateStage.idle,
      release: latest,
    );
    _showWindowsUpdateDialog(latest);
  } catch (_) {
    windowsUpdateProgress.value = const WindowsUpdateProgress();
    if (manual) {
      _showSnack('检查更新失败，请检查网络连接后重试');
    }
  }
}

Future<void> startWindowsBackgroundDownload(WindowsReleaseInfo release) async {
  final cur = windowsUpdateProgress.value;
  if (cur.stage == WindowsUpdateStage.downloading ||
      cur.stage == WindowsUpdateStage.retrying) {
    return;
  }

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

/// 构建 Windows 桌面端专属更新对话框（标题固定明确标示 Windows 桌面端，且支持「跳过此版本」记忆）
@visibleForTesting
Widget buildWindowsUpdateDialog(
  BuildContext dialogCtx,
  WindowsReleaseInfo release, {
  int currentBuild = kWindowsBuildNumber,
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
      constraints: const BoxConstraints(maxWidth: 420),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$currentLabel安装包大小：${formatApkSizeMb(release.installerSize)} · 支持后台下载与静默覆盖升级',
              style: const TextStyle(fontSize: 12.2),
            ),
            if (notes != null && notes.title.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                notes.title,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            if (notes != null && notes.summary.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(notes.summary, style: const TextStyle(fontSize: 12.8)),
            ],
            if (notes != null && notes.added.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text(
                '桌面端新增',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              ...notes.added.map(
                (e) => Text('• $e', style: const TextStyle(fontSize: 12.4)),
              ),
            ],
            if (notes != null && notes.optimized.isNotEmpty) ...[
              const SizedBox(height: 8),
              const Text(
                '体验优化',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              ...notes.optimized.map(
                (e) => Text('• $e', style: const TextStyle(fontSize: 12.4)),
              ),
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
        child: const Text('后台下载更新'),
      ),
    ],
  );
}

void _showWindowsUpdateDialog(WindowsReleaseInfo release) {
  final ctx = updateNavigatorKey.currentContext;
  if (ctx == null || _winDialogOpen) return;
  _winDialogOpen = true;
  showDialog<void>(
    context: ctx,
    builder: (dialogCtx) => buildWindowsUpdateDialog(dialogCtx, release),
  ).whenComplete(() => _winDialogOpen = false);
}

void _showSnack(String msg) {
  final ctx = updateNavigatorKey.currentContext;
  if (ctx == null) return;
  ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
    SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
  );
}
