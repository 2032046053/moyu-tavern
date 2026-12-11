import 'dart:io' show Platform, Process, ProcessStartMode;

Future<bool> openExternalDownloadUrl(String url) async {
  final clean = url.trim();
  if (clean.isEmpty) return false;
  if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
  try {
    if (Platform.isWindows) {
      await Process.start(
        'cmd',
        ['/c', 'start', '', clean],
        mode: ProcessStartMode.detached,
      );
      return true;
    }
    if (Platform.isMacOS) {
      await Process.start('open', [clean], mode: ProcessStartMode.detached);
      return true;
    }
    if (Platform.isLinux) {
      await Process.start('xdg-open', [clean], mode: ProcessStartMode.detached);
      return true;
    }
  } catch (_) {}
  return false;
}
