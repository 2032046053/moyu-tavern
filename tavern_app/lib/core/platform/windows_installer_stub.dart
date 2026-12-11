Future<String?> downloadWindowsInstallerToTemp({
  required String url,
  required int build,
  required int expectedSize,
  required void Function(int downloaded, int total, int bytesPerSec) onProgress,
}) async =>
    null;

Future<bool> launchWindowsInstallerAndExit(String installerPath) async => false;
