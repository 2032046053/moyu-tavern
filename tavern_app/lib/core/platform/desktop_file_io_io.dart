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
  final out = File(savedPath);
  if (!await out.exists() || await out.length() != bytes.length) {
    await out.writeAsBytes(bytes, flush: true);
  }
  return savedPath;
}
