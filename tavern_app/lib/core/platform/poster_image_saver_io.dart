import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

Future<String?> savePosterPngBytes({
  required Uint8List bytes,
  required String suggestedFileName,
}) async {
  if (kIsWeb) return null;
  final cleanName = suggestedFileName.endsWith('.png')
      ? suggestedFileName
      : '$suggestedFileName.png';

  if (defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux) {
    final targetPath = await FilePicker.platform.saveFile(
      dialogTitle: '保存名场面金句卡片',
      fileName: cleanName,
      type: FileType.custom,
      allowedExtensions: const <String>['png'],
    );
    if (targetPath == null || targetPath.trim().isEmpty) {
      return null;
    }
    final normalized =
        targetPath.toLowerCase().endsWith('.png') ? targetPath : '$targetPath.png';
    final file = File(normalized);
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  // Android / 移动端保存到临时可访问目录并返回路径
  final sep = Platform.pathSeparator;
  final dir = Directory('${Directory.systemTemp.path}${sep}moyu_posters');
  if (!dir.existsSync()) {
    await dir.create(recursive: true);
  }
  final out = File('${dir.path}$sep$cleanName');
  await out.writeAsBytes(bytes, flush: true);
  return out.path;
}
