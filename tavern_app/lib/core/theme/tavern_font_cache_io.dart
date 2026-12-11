import 'dart:io';
import 'dart:typed_data';

Directory _resolveFontCacheDir() {
  if (Platform.isWindows) {
    final localAppData = Platform.environment['LOCALAPPDATA']?.trim();
    if (localAppData != null && localAppData.isNotEmpty) {
      return Directory('$localAppData\\MoyuTavern\\font_cache');
    }
  }
  return Directory('${Directory.systemTemp.path}${Platform.pathSeparator}moyu_tavern_fonts');
}

File _fontFileFor(String fontId) {
  final safe = fontId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
  final dir = _resolveFontCacheDir();
  return File('${dir.path}${Platform.pathSeparator}$safe.font');
}

Future<Uint8List?> readCachedFontBytes(String fontId) async {
  try {
    final file = _fontFileFor(fontId);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    if (bytes.length < 16 * 1024) return null;
    return bytes;
  } catch (_) {
    return null;
  }
}

Future<void> writeCachedFontBytes(String fontId, Uint8List bytes) async {
  if (bytes.length < 16 * 1024) return;
  try {
    final file = _fontFileFor(fontId);
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  } catch (_) {}
}
