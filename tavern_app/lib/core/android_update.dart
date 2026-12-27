import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'platform/external_link_opener.dart';

final updateNavigatorKey = GlobalKey<NavigatorState>();
bool get supportsApkUpdate =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

const String _kAndroidSkippedBuildPrefKey = 'moyu_android_skipped_update_build';

/// 将字节数格式化为易读 MB 字符串（例如 48.2 MB）
String formatApkSizeMb(int bytes) {
  final safe = bytes < 0 ? 0 : bytes;
  return '${(safe / 1048576).toStringAsFixed(1)} MB';
}

/// 将实时下载速率格式化为易读字符串（例如 3.6 MB/s 或 640 KB/s）
String formatApkDownloadSpeed(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return '测速中…';
  if (bytesPerSecond >= 1048576) {
    return '${(bytesPerSecond / 1048576).toStringAsFixed(1)} MB/s';
  }
  final kb = (bytesPerSecond / 1024).round().clamp(1, 9999);
  return '$kb KB/s';
}

/// 将剩余下载时长格式化为易读字符串（例如 剩余约 18 秒 / 剩余约 2 分 10 秒）
String formatUpdateEta(int remainingBytes, int bytesPerSecond) {
  if (remainingBytes <= 0 || bytesPerSecond <= 0) return '';
  final sec = (remainingBytes / bytesPerSecond).ceil().clamp(1, 86400);
  if (sec < 60) return '剩余约 $sec 秒';
  if (sec < 3600) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return s > 0 ? '剩余约 $m 分 $s 秒' : '剩余约 $m 分钟';
  }
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  return m > 0 ? '剩余约 $h 小时 $m 分' : '剩余约 $h 小时';
}

/// 纯函数：判断 Android 端自动检测是否应弹窗提醒更新
bool shouldPromptAndroidAutoUpdate({
  required int installedBuild,
  required ApkRelease latest,
  required int skippedBuild,
}) {
  if (installedBuild <= 0 || latest.build <= installedBuild) return false;
  if (skippedBuild >= latest.build) return false;
  return true;
}

Future<int> getSkippedAndroidUpdateBuild() async {
  try {
    final sp = await SharedPreferences.getInstance();
    return sp.getInt(_kAndroidSkippedBuildPrefKey) ?? 0;
  } catch (_) {
    return 0;
  }
}

Future<void> setSkippedAndroidUpdateBuild(int build) async {
  try {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(_kAndroidSkippedBuildPrefKey, build);
  } catch (_) {}
}

Future<void> clearSkippedAndroidUpdateBuild() async {
  try {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_kAndroidSkippedBuildPrefKey);
  } catch (_) {}
}

/// 手机端版本更新公告（结构化展示新增功能与体验优化）
class ApkReleaseNotes {
  const ApkReleaseNotes({
    this.title = '',
    this.summary = '',
    this.added = const [],
    this.optimized = const [],
  });

  final String title;
  final String summary;
  final List<String> added;
  final List<String> optimized;

  bool get isEmpty =>
      title.isEmpty && summary.isEmpty && added.isEmpty && optimized.isEmpty;

  static List<String> _parseList(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<String>()
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
  }

  static ApkReleaseNotes? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final notes = ApkReleaseNotes(
      title: (raw['title'] is String) ? (raw['title'] as String).trim() : '',
      summary:
          (raw['summary'] is String) ? (raw['summary'] as String).trim() : '',
      added: _parseList(raw['added']),
      optimized: _parseList(raw['optimized']),
    );
    return notes.isEmpty ? null : notes;
  }
}

class ApkRelease {
  const ApkRelease(
    this.build,
    this.size,
    this.hash, {
    this.notes,
  });

  final int build;
  final int size;
  final String hash;
  final ApkReleaseNotes? notes;

  static ApkRelease parse(Map<String, dynamic> release) {
    final build = release['build'];
    final size = release['size'];
    final hash = release['sha256'];
    if (build is! int ||
        build <= 0 ||
        size is! int ||
        size <= 0 ||
        hash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException();
    }
    final notes = ApkReleaseNotes.tryParse(release['notes']);
    return ApkRelease(build, size, hash, notes: notes);
  }
}

enum ApkUpdateStage {
  idle,
  downloading,
  retrying,
  verifying,
  readyToInstall,
  failed,
}

class ApkUpdateProgress {
  const ApkUpdateProgress({
    this.stage = ApkUpdateStage.idle,
    this.release,
    this.installedBuild,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.bytesPerSecond = 0,
    this.retryAttempt = 0,
    this.maxRetries = 5,
    this.resumable = false,
    this.errorMessage,
  });

  final ApkUpdateStage stage;
  final ApkRelease? release;
  final int? installedBuild;
  final int downloadedBytes;
  final int totalBytes;
  final int bytesPerSecond;
  final int retryAttempt;
  final int maxRetries;
  final bool resumable;
  final String? errorMessage;

  bool get isActiveDownload =>
      stage == ApkUpdateStage.downloading ||
      stage == ApkUpdateStage.retrying ||
      stage == ApkUpdateStage.verifying;

  double? get fraction {
    if (stage == ApkUpdateStage.verifying) return null;
    if (totalBytes <= 0) return null;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }

  int? get percentInt {
    final f = fraction;
    if (f == null) return null;
    return (f * 100).round().clamp(0, 100);
  }

  String get etaText {
    if (stage != ApkUpdateStage.downloading) return '';
    final total = totalBytes > 0 ? totalBytes : (release?.size ?? 0);
    return formatUpdateEta(total - downloadedBytes, bytesPerSecond);
  }

  String get progressSummary {
    final total = totalBytes > 0 ? totalBytes : (release?.size ?? 0);
    return switch (stage) {
      ApkUpdateStage.downloading =>
        '已下载 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)} · ${formatApkDownloadSpeed(bytesPerSecond)}',
      ApkUpdateStage.retrying =>
        '网络波动，已保留 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)}，正在自动断点续传 (${retryAttempt > 0 ? retryAttempt : 1}/$maxRetries)…',
      ApkUpdateStage.verifying =>
        '正在校验安装包完整性（${formatApkSizeMb(total)}）…',
      ApkUpdateStage.readyToInstall =>
        'Build #${release?.build ?? 0} 已下载完成（${formatApkSizeMb(total)}），点击立即安装',
      ApkUpdateStage.failed => errorMessage ??
          (downloadedBytes > 0
              ? '传输中断（已保存 ${formatApkSizeMb(downloadedBytes)} / ${formatApkSizeMb(total)}），点击继续续传'
              : '后台下载中断，点击重新尝试'),
      ApkUpdateStage.idle => '检测酒馆官方最新签名 APK 版本',
    };
  }

  ApkUpdateProgress copyWith({
    ApkUpdateStage? stage,
    ApkRelease? release,
    int? installedBuild,
    int? downloadedBytes,
    int? totalBytes,
    int? bytesPerSecond,
    int? retryAttempt,
    int? maxRetries,
    bool? resumable,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ApkUpdateProgress(
      stage: stage ?? this.stage,
      release: release ?? this.release,
      installedBuild: installedBuild ?? this.installedBuild,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      bytesPerSecond: bytesPerSecond ?? this.bytesPerSecond,
      retryAttempt: retryAttempt ?? this.retryAttempt,
      maxRetries: maxRetries ?? this.maxRetries,
      resumable: resumable ?? this.resumable,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// 全局后台更新状态通知器（设置页与通知弹窗实时监听，零阻塞主界面操作）
final ValueNotifier<ApkUpdateProgress> apkUpdateProgress =
    ValueNotifier<ApkUpdateProgress>(const ApkUpdateProgress());

const _channel = MethodChannel('icu.moyubooks.tavern/update');
bool _channelListenerBound = false;
bool _checking = false;
bool _installPromptOpen = false;
int? _promptedBuild;
int? _promptedReadyBuild;
DateTime? _lastCheck;

@visibleForTesting
void debugResetAndroidUpdateState() {
  _checking = false;
  _installPromptOpen = false;
  _promptedBuild = null;
  _promptedReadyBuild = null;
  _lastCheck = null;
  apkUpdateProgress.value = const ApkUpdateProgress();
}

void _ensureChannelListener() {
  if (_channelListenerBound) return;
  _channelListenerBound = true;
  _channel.setMethodCallHandler(_handleNativeCallback);
}

int _toInt(Object? value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return fallback;
}

Future<dynamic> _handleNativeCallback(MethodCall call) async {
  final args = call.arguments is Map ? call.arguments as Map : const {};
  final current = apkUpdateProgress.value;
  switch (call.method) {
    case 'onProgress':
      final downloaded = _toInt(args['downloadedBytes'], current.downloadedBytes);
      final total = _toInt(
        args['totalBytes'],
        current.totalBytes > 0 ? current.totalBytes : (current.release?.size ?? 0),
      );
      final speed = _toInt(args['bytesPerSecond'], 0);
      final stageStr = args['stage']?.toString() ?? 'downloading';
      final nextStage = switch (stageStr) {
        'verifying' => ApkUpdateStage.verifying,
        'retrying' => ApkUpdateStage.retrying,
        _ => ApkUpdateStage.downloading,
      };
      apkUpdateProgress.value = current.copyWith(
        stage: nextStage,
        downloadedBytes: downloaded,
        totalBytes: total,
        bytesPerSecond: speed,
        retryAttempt: _toInt(args['retryAttempt'], 0),
        maxRetries: _toInt(args['maxRetries'], current.maxRetries),
        resumable: downloaded > 0 && downloaded < total,
        clearError: true,
      );
      break;
    case 'onCompleted':
      final release = current.release;
      final total = release?.size ?? _toInt(args['size'], current.totalBytes);
      apkUpdateProgress.value = current.copyWith(
        stage: ApkUpdateStage.readyToInstall,
        downloadedBytes: total,
        totalBytes: total,
        bytesPerSecond: 0,
        retryAttempt: 0,
        resumable: false,
        clearError: true,
      );
      if (release != null) {
        unawaited(_showReadyToInstallDialog(release));
      }
      break;
    case 'onFailed':
      final msg = args['message']?.toString().trim();
      final downloaded = _toInt(args['downloadedBytes'], current.downloadedBytes);
      final total = _toInt(
        args['totalBytes'],
        current.totalBytes > 0 ? current.totalBytes : (current.release?.size ?? 0),
      );
      final canResume = args['resumable'] == true && downloaded > 0;
      final errText =
          (msg != null && msg.isNotEmpty) ? msg : '下载失败，请检查网络后重试。';
      apkUpdateProgress.value = current.copyWith(
        stage: ApkUpdateStage.failed,
        downloadedBytes: downloaded,
        totalBytes: total,
        bytesPerSecond: 0,
        retryAttempt: 0,
        resumable: canResume,
        errorMessage: errText,
      );
      _showNonBlockingFailureSnackBar(
        errText,
        current.release,
        canResume: canResume,
      );
      break;
    case 'onCancelled':
      final downloaded = _toInt(args['downloadedBytes'], 0);
      final canResume = args['resumable'] == true && downloaded > 0;
      apkUpdateProgress.value = canResume && current.release != null
          ? current.copyWith(
              stage: ApkUpdateStage.failed,
              downloadedBytes: downloaded,
              bytesPerSecond: 0,
              retryAttempt: 0,
              resumable: true,
              errorMessage:
                  '已暂停下载（保留 ${formatApkSizeMb(downloaded)} 进度），点击可随时续传',
            )
          : const ApkUpdateProgress();
      final ctx = updateNavigatorKey.currentState?.overlay?.context;
      if (ctx != null && ctx.mounted) {
        _showUpdateSnackBar(
          ctx,
          SnackBar(
            content: Text(
              canResume
                  ? '已暂停后台更新，已保留 ${formatApkSizeMb(downloaded)} 断点进度'
                  : '已取消后台更新下载',
            ),
          ),
        );
      }
      break;
  }
  return null;
}

void _showUpdateSnackBar(BuildContext context, SnackBar snackBar) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(snackBar);
}

void _showNonBlockingFailureSnackBar(
  String message,
  ApkRelease? release, {
  bool canResume = false,
}) {
  final ctx = updateNavigatorKey.currentState?.overlay?.context;
  if (ctx == null || !ctx.mounted) return;
  _showUpdateSnackBar(
    ctx,
    SnackBar(
      duration: const Duration(seconds: 5),
      persist: false,
      showCloseIcon: true,
      content: Text(message),
      action: release != null
          ? SnackBarAction(
              label: canResume ? '继续下载' : '重试',
              onPressed: () {
                unawaited(
                  startBackgroundApkUpdate(
                    release,
                    installedBuild: apkUpdateProgress.value.installedBuild,
                  ),
                );
              },
            )
          : null,
    ),
  );
}

Future<int> _queryNativePartialBytes(ApkRelease release) async {
  try {
    final res = await _channel.invokeMethod<Object?>('getPartialBytes', {
      'build': release.build,
      'size': release.size,
      'hash': release.hash,
    });
    final bytes = _toInt(res, 0);
    return bytes.clamp(0, release.size);
  } catch (_) {
    return 0;
  }
}

/// 启动手机系统通知栏后台下载（原生支持 HTTP Range 断点续传与弱网自动重连，下载期间可正常使用应用）
Future<void> startBackgroundApkUpdate(
  ApkRelease release, {
  int? installedBuild,
}) async {
  if (!supportsApkUpdate) return;
  _ensureChannelListener();

  final cur = apkUpdateProgress.value;
  if (cur.isActiveDownload && cur.release?.build == release.build) {
    return;
  }

  var resumeBytes = (cur.release?.build == release.build &&
          cur.release?.hash == release.hash &&
          cur.downloadedBytes > 0 &&
          cur.downloadedBytes < release.size)
      ? cur.downloadedBytes
      : 0;
  if (resumeBytes == 0) {
    final diskBytes = await _queryNativePartialBytes(release);
    if (diskBytes > 0 && diskBytes < release.size) {
      resumeBytes = diskBytes;
    }
  }

  apkUpdateProgress.value = ApkUpdateProgress(
    stage: ApkUpdateStage.downloading,
    release: release,
    installedBuild: installedBuild ?? cur.installedBuild,
    downloadedBytes: resumeBytes,
    totalBytes: release.size,
    bytesPerSecond: 0,
    resumable: resumeBytes > 0,
  );

  final ctx = updateNavigatorKey.currentState?.overlay?.context;
  if (ctx != null && ctx.mounted) {
    _showUpdateSnackBar(
      ctx,
      SnackBar(
        duration: const Duration(seconds: 3),
        content: Text(
          resumeBytes > 0
              ? '正在从断点（${formatApkSizeMb(resumeBytes)} / ${formatApkSizeMb(release.size)}）继续后台下载 Build #${release.build}'
              : '已移至手机通知栏后台下载 Build #${release.build}（${formatApkSizeMb(release.size)}），支持断点续传',
        ),
      ),
    );
  }

  try {
    await _channel.invokeMethod<bool>('startBackgroundDownload', {
      'build': release.build,
      'size': release.size,
      'hash': release.hash,
    });
  } on MissingPluginException {
    // 兼容旧测试桩或不支持后台通道的环境，静默回退到旧 download 方法但不阻断主界面
    try {
      await _channel.invokeMethod<void>('download', {
        'build': release.build,
        'size': release.size,
        'hash': release.hash,
      });
      apkUpdateProgress.value = apkUpdateProgress.value.copyWith(
        stage: ApkUpdateStage.readyToInstall,
        downloadedBytes: release.size,
        totalBytes: release.size,
        bytesPerSecond: 0,
      );
      unawaited(_showReadyToInstallDialog(release));
    } on PlatformException catch (e) {
      final err = e.message ?? '下载失败，请重试。';
      apkUpdateProgress.value = apkUpdateProgress.value.copyWith(
        stage: ApkUpdateStage.failed,
        errorMessage: err,
      );
      _showNonBlockingFailureSnackBar(err, release);
    }
  } on PlatformException catch (e) {
    final err = e.message ?? '启动后台下载失败，请重试。';
    apkUpdateProgress.value = apkUpdateProgress.value.copyWith(
      stage: ApkUpdateStage.failed,
      errorMessage: err,
    );
    _showNonBlockingFailureSnackBar(err, release);
  }
}

/// 暂停正在进行的后台更新下载并完整保留本地断点分片
Future<void> pauseBackgroundApkUpdate() async {
  if (!supportsApkUpdate) return;
  final current = apkUpdateProgress.value;
  try {
    await _channel.invokeMethod<bool>('cancelDownload', {
      'deletePartial': false,
    });
  } catch (_) {}
  if (current.release != null && current.downloadedBytes > 0) {
    apkUpdateProgress.value = current.copyWith(
      stage: ApkUpdateStage.failed,
      bytesPerSecond: 0,
      retryAttempt: 0,
      resumable: true,
      errorMessage:
          '已暂停下载（保留 ${formatApkSizeMb(current.downloadedBytes)} 进度），点击可随时续传',
    );
  }
}

/// 取消正在进行的后台更新下载（默认清理断点分片）
Future<void> cancelBackgroundApkUpdate({bool deletePartial = true}) async {
  if (!supportsApkUpdate) return;
  try {
    await _channel.invokeMethod<bool>('cancelDownload', {
      'deletePartial': deletePartial,
    });
  } catch (_) {}
  apkUpdateProgress.value = const ApkUpdateProgress();
}

/// 展示安卓后台下载实时进度详情弹窗（支持暂停留断点、放弃取消与收起）
Future<void> showAndroidDownloadProgressDialog() async {
  final ctx = updateNavigatorKey.currentState?.overlay?.context;
  if (ctx == null || !ctx.mounted) return;
  await showDialog<void>(
    context: ctx,
    barrierDismissible: true,
    builder: (_) => const _DownloadProgressDetailDialog(),
  );
}

/// 手动或自动检查应用更新
Future<void> checkApkUpdate({bool manual = false}) async {
  if (!supportsApkUpdate || _checking) return;
  _ensureChannelListener();

  final current = apkUpdateProgress.value;
  if (current.isActiveDownload) {
    if (manual) {
      final ctx = updateNavigatorKey.currentState?.overlay?.context;
      if (ctx != null && ctx.mounted) {
        await showDialog<void>(
          context: ctx,
          barrierDismissible: true,
          builder: (_) => const _DownloadProgressDetailDialog(),
        );
      }
    }
    return;
  }

  final now = DateTime.now();
  if (!manual &&
      _lastCheck != null &&
      now.difference(_lastCheck!) < const Duration(hours: 1)) {
    return;
  }
  _checking = true;
  try {
    final installed = await _channel.invokeMethod<int>('installedBuild');
    if (installed == null) throw const FormatException();
    final response = await http
        .get(Uri.https('tavern.moyubooks.icu', '/api/app/android/latest'))
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) throw const FormatException();
    final release = ApkRelease.parse(
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>);
    final context = updateNavigatorKey.currentState?.overlay?.context;
    if (context == null || !context.mounted) return;
    _lastCheck = now;
    if (release.build <= installed) {
      if (apkUpdateProgress.value.stage == ApkUpdateStage.readyToInstall) {
        apkUpdateProgress.value = const ApkUpdateProgress();
      }
      if (manual) {
        _showUpdateSnackBar(
          context,
          SnackBar(content: Text('当前已是最新版本（Build #$installed）')),
        );
      }
      return;
    }

    // 若同版本安装包已在本地下载完成，直接弹出安装提示，无需重复下载
    if (current.stage == ApkUpdateStage.readyToInstall &&
        current.release?.build == release.build &&
        current.release?.hash == release.hash) {
      if (manual || _promptedReadyBuild != release.build) {
        await _showReadyToInstallDialog(release);
      }
      return;
    }

    if (!manual) {
      final skippedBuild = await getSkippedAndroidUpdateBuild();
      if (!shouldPromptAndroidAutoUpdate(
        installedBuild: installed,
        latest: release,
        skippedBuild: skippedBuild,
      )) {
        return;
      }
      if (_promptedBuild == release.build) return;
    }

    final partialBytes = await _queryNativePartialBytes(release);
    if (!context.mounted) return;
    // 若本地已缓存完整且通过校验的 APK（例如上次下载完未立即安装），直接秒弹安装提示无需重下
    if (partialBytes >= release.size && release.size > 0) {
      apkUpdateProgress.value = ApkUpdateProgress(
        stage: ApkUpdateStage.readyToInstall,
        release: release,
        installedBuild: installed,
        downloadedBytes: release.size,
        totalBytes: release.size,
      );
      await _showReadyToInstallDialog(release);
      return;
    }

    _promptedBuild = release.build;
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _UpdateAnnouncementDialog(
        installed,
        release,
        resumedBytes: partialBytes < release.size ? partialBytes : 0,
      ),
    );
  } catch (_) {
    final context = updateNavigatorKey.currentState?.overlay?.context;
    if (manual && context != null && context.mounted) {
      _showUpdateSnackBar(
        context,
        const SnackBar(content: Text('暂时无法获取更新，请稍后重试。')),
      );
    }
  } finally {
    _checking = false;
  }
}

/// 下载并校验完成后弹出的安装提示弹窗（可随时关闭，不锁死应用）
Future<void> _showReadyToInstallDialog(ApkRelease release) async {
  if (_installPromptOpen) return;
  final ctx = updateNavigatorKey.currentState?.overlay?.context;
  if (ctx == null || !ctx.mounted) return;
  _installPromptOpen = true;
  _promptedReadyBuild = release.build;
  try {
    await showDialog<void>(
      context: ctx,
      barrierDismissible: true,
      builder: (_) => _ReadyToInstallDialog(release),
    );
  } finally {
    _installPromptOpen = false;
  }
}

/// 供设置页点击「新版本已就绪」时直接拉起安装提示弹窗
Future<void> promptInstallDownloadedApk() async {
  final release = apkUpdateProgress.value.release;
  if (release == null ||
      apkUpdateProgress.value.stage != ApkUpdateStage.readyToInstall) {
    await checkApkUpdate(manual: true);
    return;
  }
  await _showReadyToInstallDialog(release);
}

class UpdateObserver extends StatefulWidget {
  const UpdateObserver({super.key, required this.child});
  final Widget child;
  @override
  State<UpdateObserver> createState() => _UpdateObserverState();
}

class _UpdateObserverState extends State<UpdateObserver>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    _ensureChannelListener();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) checkApkUpdate();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) checkApkUpdate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 发现新版本 · 更新公告弹窗（非强制、可关闭，点击「后台更新」立刻收起并在通知栏静默下载）
class _UpdateAnnouncementDialog extends StatelessWidget {
  const _UpdateAnnouncementDialog(
    this.installed,
    this.release, {
    this.resumedBytes = 0,
  });

  final int installed;
  final ApkRelease release;
  final int resumedBytes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final notes = release.notes;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              Icons.system_update_rounded,
              size: 20,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '发现新版本 · Build #${release.build}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '当前 Build #$installed · 安装包 ${formatApkSizeMb(release.size)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.textTheme.bodySmall?.color,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380, maxHeight: 340),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ReleaseNotesCard(notes: notes),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.notifications_active_outlined,
                    size: 15,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      resumedBytes > 0
                          ? '检测到本地已缓存 ${formatApkSizeMb(resumedBytes)} 断点进度，点击「继续下载」将自动接力续传，无需重新下载。'
                          : '点击「后台更新」后将在手机通知栏显示已下载 MB 与实时网速（支持断网自动续传），不影响正常使用。',
                      style: TextStyle(
                        fontSize: 11.8,
                        height: 1.45,
                        color: theme.textTheme.bodySmall?.color,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('android_update_browser_download_btn'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.open_in_browser_rounded, size: 15),
                  label: const Text(
                    '改用浏览器下载 APK',
                    style: TextStyle(fontSize: 12),
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    unawaited(
                      openExternalDownloadUrl(
                        'https://tavern.moyubooks.icu/downloads/moyu-tavern-latest.apk',
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('android_update_skip_build_btn'),
          onPressed: () async {
            await setSkippedAndroidUpdateBuild(release.build);
            if (context.mounted) {
              Navigator.pop(context);
              _showUpdateSnackBar(
                context,
                SnackBar(
                  content: Text(
                    '已跳过 Build #${release.build}，后续仍可在设置中手动检查更新',
                  ),
                ),
              );
            }
          },
          child: const Text('跳过此版本'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('稍后'),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.download_rounded, size: 18),
          onPressed: () {
            Navigator.pop(context);
            unawaited(clearSkippedAndroidUpdateBuild());
            unawaited(
              startBackgroundApkUpdate(
                release,
                installedBuild: installed,
              ),
            );
          },
          label: Text(resumedBytes > 0 ? '继续下载' : '后台更新'),
        ),
      ],
    );
  }
}

/// 更新公告卡片（结构化展示新增功能与优化项目，供 Android/Windows 弹窗、下载中心与更新日志共享）
class ReleaseNotesCard extends StatelessWidget {
  const ReleaseNotesCard({super.key, required this.notes});

  final ApkReleaseNotes? notes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasNotes = notes != null && !notes!.isEmpty;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.campaign_rounded,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  (hasNotes && notes!.title.isNotEmpty)
                      ? notes!.title
                      : '版本更新公告',
                  style: const TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          if (!hasNotes) ...[
            const SizedBox(height: 6),
            Text(
              '本次更新带来体验优化与稳定性修复，建议在后台升级至最新版本。',
              style: TextStyle(
                fontSize: 12.2,
                height: 1.45,
                color: theme.textTheme.bodyMedium?.color,
              ),
            ),
          ] else ...[
            if (notes!.summary.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                notes!.summary,
                style: TextStyle(
                  fontSize: 12.2,
                  height: 1.45,
                  color: theme.textTheme.bodyMedium?.color,
                ),
              ),
            ],
            if (notes!.added.isNotEmpty) ...[
              const SizedBox(height: 10),
              const _NotesSectionHeader(
                label: '新增功能',
                color: Color(0xFF10B981),
              ),
              const SizedBox(height: 5),
              for (final item in notes!.added)
                _NotesBulletRow(text: item, dotColor: const Color(0xFF10B981)),
            ],
            if (notes!.optimized.isNotEmpty) ...[
              const SizedBox(height: 10),
              _NotesSectionHeader(
                label: '优化与修复',
                color: scheme.primary,
              ),
              const SizedBox(height: 5),
              for (final item in notes!.optimized)
                _NotesBulletRow(text: item, dotColor: scheme.primary),
            ],
          ],
        ],
      ),
    );
  }
}

class _NotesSectionHeader extends StatelessWidget {
  const _NotesSectionHeader({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _NotesBulletRow extends StatelessWidget {
  const _NotesBulletRow({required this.text, required this.dotColor});

  final String text;
  final Color dotColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 5,
            height: 5,
            margin: const EdgeInsets.only(top: 6.5, right: 7),
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12.2, height: 1.42),
            ),
          ),
        ],
      ),
    );
  }
}

/// 后台下载中在设置页点击时弹出的轻量实时进度查看框（随时可关，不中断后台下载）
class _DownloadProgressDetailDialog extends StatelessWidget {
  const _DownloadProgressDetailDialog();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<ApkUpdateProgress>(
      valueListenable: apkUpdateProgress,
      builder: (context, progress, _) {
        final buildNum = progress.release?.build ?? 0;
        final pct = progress.percentInt;
        final eta = progress.etaText;
        final notes = progress.release?.notes;
        return AlertDialog(
          key: const Key('android_download_progress_dialog'),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  '后台更新进行中 · Build #$buildNum',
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
            constraints: const BoxConstraints(maxWidth: 380, maxHeight: 320),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: progress.fraction,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    eta.isNotEmpty
                        ? '${progress.progressSummary}（$eta）'
                        : progress.progressSummary,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '进度已同步至手机系统通知栏，可随时收起继续使用酒馆，下载完成后自动弹出安装提示。',
                    style: TextStyle(fontSize: 12, height: 1.4),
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
            TextButton(
              key: const Key('android_pause_download_btn'),
              onPressed: () {
                Navigator.pop(context);
                unawaited(pauseBackgroundApkUpdate());
              },
              child: const Text('暂停留断点'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                unawaited(cancelBackgroundApkUpdate(deletePartial: true));
              },
              child: const Text('取消下载'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('继续后台下载'),
            ),
          ],
        );
      },
    );
  }
}

/// 下载校验完成后弹出的安装确认弹窗
class _ReadyToInstallDialog extends StatefulWidget {
  const _ReadyToInstallDialog(this.release);

  final ApkRelease release;

  @override
  State<_ReadyToInstallDialog> createState() => _ReadyToInstallDialogState();
}

class _ReadyToInstallDialogState extends State<_ReadyToInstallDialog> {
  bool _opening = false;
  bool _needPermissionRetry = false;
  String? _message;

  Future<void> _installNow() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _message = null;
    });
    try {
      final opened = await _channel.invokeMethod<bool>('install');
      if (!mounted) return;
      if (opened == true) {
        Navigator.pop(context);
      } else {
        setState(() {
          _needPermissionRetry = true;
          _message = '请在系统设置中允许墨屿酒馆安装应用，返回后点「继续安装」。';
        });
      }
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _message = e.message ?? '无法打开系统安装程序，请重试。');
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = widget.release;
    final notes = release.notes;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            Icons.verified_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '新版本已下载完成 · Build #${release.build}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380, maxHeight: 320),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '安装包（${formatApkSizeMb(release.size)}）已完成安全校验，支持免卸载直接覆盖安装。',
                style: const TextStyle(fontSize: 13, height: 1.45),
              ),
              if (notes != null && !notes.isEmpty) ...[
                const SizedBox(height: 10),
                ReleaseNotesCard(notes: notes),
              ],
              if (_message != null) ...[
                const SizedBox(height: 10),
                Text(
                  _message!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(context).colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _opening ? null : () => Navigator.pop(context),
          child: const Text('稍后安装'),
        ),
        FilledButton(
          onPressed: _opening ? null : _installNow,
          child: Text(_needPermissionRetry ? '继续安装' : '立即安装'),
        ),
      ],
    );
  }
}
