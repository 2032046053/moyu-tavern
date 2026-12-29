import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

Future<Uint8List?> readLocalFileBytes(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    return await file.readAsBytes();
  } catch (_) {
    return null;
  }
}

Future<String?> saveBytesAsFile({
  required Uint8List bytes,
  required String fileName,
  String mimeType = 'application/octet-stream',
  String dialogTitle = '保存文件',
}) async {
  final savedPath = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    bytes: bytes,
  );
  if (savedPath == null || savedPath.trim().isEmpty) {
    return null;
  }
  // Android / iOS 通过 SAF / UIDocumentPicker 传入 bytes 时已由系统原生完成写入，
  // 且返回的 savedPath 可能是 content:// URI，不可再用 File(savedPath).writeAsBytes 二次覆写。
  final isMobilePlatform = Platform.isAndroid || Platform.isIOS;
  final isContentUri = savedPath.startsWith('content://');
  if (!isMobilePlatform && !isContentUri) {
    final out = File(savedPath);
    if (!await out.exists() || await out.length() != bytes.length) {
      await out.writeAsBytes(bytes, flush: true);
    }
  }
  return savedPath;
}
