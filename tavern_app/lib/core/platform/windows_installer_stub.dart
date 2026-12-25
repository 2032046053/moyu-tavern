/// Windows 更新包下载结果（支持断点续传状态回传）
class WindowsDownloadOutcome {
  const WindowsDownloadOutcome({
    this.savedPath,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.resumable = false,
    this.cancelled = false,
    this.errorMessage,
  });

  final String? savedPath;
  final int downloadedBytes;
  final int totalBytes;
  final bool resumable;
  final bool cancelled;
  final String? errorMessage;

  bool get isSuccess => savedPath != null && savedPath!.isNotEmpty;
}

class WindowsDownloadCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

Future<int> getPartialWindowsInstallerBytes({
  required int build,
  required int expectedSize,
  String expectedSha256 = '',
}) async =>
    0;

Future<String?> getCachedReadyWindowsInstallerPath({
  required int build,
  required int expectedSize,
  String expectedSha256 = '',
}) async =>
    null;

Future<WindowsDownloadOutcome> downloadWindowsInstallerToTemp({
  required List<String> urls,
  required int build,
  required int expectedSize,
  String expectedSha256 = '',
  required void Function(int downloaded, int total, int bytesPerSec) onProgress,
  void Function(int attempt, int maxRetries, int downloaded, int total)? onRetry,
  void Function()? onVerifying,
  WindowsDownloadCancelToken? cancelToken,
}) async =>
    const WindowsDownloadOutcome(errorMessage: '当前平台不支持桌面端安装包下载');

Future<bool> launchWindowsInstallerAndExit(String installerPath) async => false;
