import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/desktop_file_io.dart';
import 'character.dart';
import 'portrait_media.dart';

/// 标准 SillyTavern Character Card V2 PNG 嵌卡编码与导出引擎。
/// 将角色卡元数据打包为 `chara` Base64 JSON 写入 PNG `tEXt` 数据块（带标准 IEEE CRC32 校验），
/// 可被 SillyTavern、RisuAI 与墨屿酒馆 100% 无损重新导入。
class CharacterCardPngExporter {
  static const List<int> _pngSignature = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  ];

  static final List<int> _crcTable = _buildCrcTable();

  static List<int> _buildCrcTable() {
    final table = List<int>.filled(256, 0);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[n] = c & 0xFFFFFFFF;
    }
    return table;
  }

  static int _crc32(List<int> bytes) {
    var c = 0xFFFFFFFF;
    for (final b in bytes) {
      c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static Map<String, dynamic> buildCardV2Json(CharacterCardModel card) {
    final data = <String, dynamic>{
      'name': card.name,
      'description': card.systemPersona,
      'personality': card.tagline,
      'scenario': card.initialLocation,
      'first_mes': card.openingMessage,
      'mes_example': '',
      'creator_notes': card.title,
      'system_prompt': '',
      'post_history_instructions': '',
      'alternate_greetings': card.alternateGreetings,
      'tags': card.tags,
      'creator': '墨屿酒馆',
      'character_version': '2.0',
      'extensions': <String, dynamic>{
        'moyu_tavern': <String, dynamic>{
          'id': card.id,
          'initialLocation': card.initialLocation,
          'initialAffinity': card.initialAffinity,
          'enableStatusBar': card.enableStatusBar,
          'portraitType': card.effectivePortraitType.apiValue,
          'voiceConfig': card.effectiveVoiceConfig.toJson(),
        },
      },
    };
    return <String, dynamic>{
      'spec': 'chara_card_v2',
      'spec_version': '2.0',
      'name': card.name,
      'description': card.systemPersona,
      'personality': card.tagline,
      'scenario': card.initialLocation,
      'first_mes': card.openingMessage,
      'creator_notes': card.title,
      'tags': card.tags,
      'data': data,
    };
  }

  /// 将任意合法 PNG 字节流安全注入 `tEXt` (`chara`) 数据块（自动替换旧的 `chara` 块）。
  static Uint8List embedCharaChunkIntoPng(
    Uint8List sourcePng,
    Map<String, dynamic> cardJson,
  ) {
    if (sourcePng.length < 16) {
      throw const FormatException('源 PNG 数据不完整');
    }
    for (var i = 0; i < 8; i++) {
      if (sourcePng[i] != _pngSignature[i]) {
        throw const FormatException('源图像不是有效的 PNG 格式');
      }
    }

    final encodedJson = base64Encode(utf8.encode(jsonEncode(cardJson)));
    final chunkData = <int>[
      ...utf8.encode('chara'),
      0,
      ...utf8.encode(encodedJson),
    ];
    final textChunk = _buildChunk('tEXt', chunkData);

    final out = BytesBuilder(copy: false);
    out.add(_pngSignature);

    var offset = 8;
    var inserted = false;
    final view = ByteData.sublistView(sourcePng);
    while (offset + 12 <= sourcePng.length) {
      final length = view.getUint32(offset, Endian.big);
      final chunkEnd = offset + 12 + length;
      if (chunkEnd > sourcePng.length) break;
      final type = String.fromCharCodes(sourcePng.sublist(offset + 4, offset + 8));

      // 跳过旧的 chara tEXt 块，防止重复冲突
      var skipChunk = false;
      if (type == 'tEXt' && length >= 6) {
        final keyPrefix =
            String.fromCharCodes(sourcePng.sublist(offset + 8, offset + 14));
        if (keyPrefix == 'chara\x00') {
          skipChunk = true;
        }
      }

      if (type == 'IEND' && !inserted) {
        out.add(textChunk);
        inserted = true;
      }
      if (!skipChunk) {
        out.add(sourcePng.sublist(offset, chunkEnd));
      }
      offset = chunkEnd;
    }

    if (!inserted) {
      out.add(textChunk);
      out.add(_buildChunk('IEND', const <int>[]));
    }
    return out.toBytes();
  }

  static Uint8List _buildChunk(String type, List<int> data) {
    final typeBytes = ascii.encode(type);
    final crcInput = <int>[...typeBytes, ...data];
    final crc = _crc32(crcInput);
    final header = ByteData(4)..setUint32(0, data.length, Endian.big);
    final footer = ByteData(4)..setUint32(0, crc, Endian.big);
    final builder = BytesBuilder(copy: false)
      ..add(header.buffer.asUint8List())
      ..add(typeBytes)
      ..add(data)
      ..add(footer.buffer.asUint8List());
    return builder.toBytes();
  }

  /// 生成一张优雅的 512×768 兜底封面 PNG（当角色立绘为视频或远程不可达时使用）
  static Future<Uint8List> _renderFallbackCoverPng(
    CharacterCardModel card,
  ) async {
    const w = 512.0;
    const h = 768.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder, const ui.Rect.fromLTWH(0, 0, w, h));
    final colors = card.themeColors.length >= 2
        ? card.themeColors
        : const [ui.Color(0xFF1F163D), ui.Color(0xFF392363)];
    final bgPaint = ui.Paint()
      ..shader = ui.Gradient.linear(
        ui.Offset.zero,
        const ui.Offset(w, h),
        colors,
      );
    canvas.drawRect(const ui.Rect.fromLTWH(0, 0, w, h), bgPaint);

    final glowPaint = ui.Paint()
      ..color = card.accentColor.withValues(alpha: 0.25);
    canvas.drawCircle(const ui.Offset(w * 0.5, h * 0.36), 170, glowPaint);

    final picture = recorder.endRecording();
    final image = await picture.toImage(w.toInt(), h.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (byteData == null) {
      throw StateError('无法生成角色卡 PNG 封面');
    }
    return byteData.buffer.asUint8List();
  }

  static Future<Uint8List> _ensurePngBytes(Uint8List rawBytes) async {
    var isPng = rawBytes.length >= 8;
    if (isPng) {
      for (var i = 0; i < 8; i++) {
        if (rawBytes[i] != _pngSignature[i]) {
          isPng = false;
          break;
        }
      }
    }
    if (isPng) return rawBytes;

    // JPG / WebP 等静态封面通过 Flutter 图形管线无损转码为 PNG
    final codec = await ui.instantiateImageCodec(rawBytes);
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    if (bd == null) {
      throw const FormatException('无法将立绘封面转码为 PNG');
    }
    return bd.buffer.asUint8List();
  }

  static Future<Uint8List> _resolveCoverPngBytes(
    CharacterCardModel card,
  ) async {
    final candidates = <String>[
      if (card.portraitMeta.posterUrl.trim().isNotEmpty)
        card.portraitMeta.posterUrl.trim(),
      if ((card.avatarMediaSource ?? '').trim().isNotEmpty)
        card.avatarMediaSource!.trim(),
      if ((card.portraitAssetOrUrl ?? '').trim().isNotEmpty)
        card.portraitAssetOrUrl!.trim(),
    ];

    for (final src in candidates) {
      final lower = src.toLowerCase();
      if (lower.endsWith('.mp4') ||
          lower.endsWith('.webm') ||
          lower.endsWith('.json') ||
          lower.endsWith('.moc3')) {
        continue;
      }
      try {
        if (src.startsWith('assets/')) {
          final data = await rootBundle.load(src);
          return await _ensurePngBytes(data.buffer.asUint8List());
        }
        if (src.startsWith('data:image/')) {
          final comma = src.indexOf(',');
          if (comma > 0) {
            final bytes = base64Decode(src.substring(comma + 1));
            return await _ensurePngBytes(bytes);
          }
        }
        final url = resolveTavernMediaUrl(src);
        if (url.startsWith('http://') || url.startsWith('https://')) {
          final headers = <String, String>{};
          if (TavernApiClient.instance.hasToken &&
              url.startsWith(TavernApiClient.instance.baseUrl)) {
            headers['Authorization'] =
                'Bearer ${TavernApiClient.instance.accessToken}';
          }
          final resp = await http
              .get(Uri.parse(url), headers: headers)
              .timeout(const Duration(seconds: 15));
          if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
            return await _ensurePngBytes(resp.bodyBytes);
          }
        }
      } catch (_) {
        // 单个来源拉取失败自动回退下一候选或生成高定渐变封面
      }
    }
    return _renderFallbackCoverPng(card);
  }

  /// 一键构建并保存标准 SillyTavern V2 PNG 角色卡文件（Web 自动下载，桌面/移动端弹保存框）。
  static Future<String?> exportCharacterCardPng(CharacterCardModel card) async {
    final basePng = await _resolveCoverPngBytes(card);
    final v2Json = buildCardV2Json(card);
    final embedded = embedCharaChunkIntoPng(basePng, v2Json);
    final safeName = card.name
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    final fileName = '${safeName.isEmpty ? "tavern_character" : safeName}_card_v2.png';
    return saveBytesAsFile(
      bytes: embedded,
      fileName: fileName,
      mimeType: 'image/png',
      dialogTitle: '导出 SillyTavern 标准 PNG 角色卡',
    );
  }
}
