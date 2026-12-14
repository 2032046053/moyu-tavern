import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/desktop_file_io.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../presets/presentation/preset_controller.dart';
import '../../worldbook/presentation/worldbook_controller.dart';

/// 个人账号整号数据一键导出 / 跨账号迁移恢复组件（含自建角色、世界书、预设、身份、快捷短语与本地金句书签）
class PersonalBackupTile extends ConsumerStatefulWidget {
  const PersonalBackupTile({super.key});

  @override
  ConsumerState<PersonalBackupTile> createState() => _PersonalBackupTileState();
}

class _PersonalBackupTileState extends ConsumerState<PersonalBackupTile> {
  bool _busy = false;

  Future<void> _exportBundle() async {
    if (_busy) return;
    if (!TavernApiClient.instance.hasToken) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先登录账号后再导出个人数据备份包')),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final bundle = await TavernApiClient.instance
          .getJson('/api/auth/me/export-bundle');
      // 顺带打包本地金句书签，换设备导入不丢收藏
      final prefs = await SharedPreferences.getInstance();
      final localBookmarks = <String, List<String>>{};
      for (final k in prefs.getKeys()) {
        if (k.startsWith('tavern_chat_bookmarks_')) {
          final list = prefs.getStringList(k);
          if (list != null && list.isNotEmpty) {
            localBookmarks[k] = list;
          }
        }
      }
      final full = Map<String, dynamic>.from(bundle)
        ..['localBookmarks'] = localBookmarks;
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      final jsonText = const JsonEncoder.withIndent('  ').convert(full);
      final saved = await saveBytesAsFile(
        bytes: Uint8List.fromList(utf8.encode(jsonText)),
        fileName: 'moyu_tavern_account_backup_$stamp.json',
        mimeType: 'application/json; charset=utf-8',
        dialogTitle: '保存墨屿酒馆个人资产备份包',
      );
      if (!mounted) return;
      if (saved != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已导出个人整号备份包（不含密码/密钥）：$saved')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导出备份失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importBundle() async {
    if (_busy) return;
    if (!TavernApiClient.instance.hasToken) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先登录账号后再导入个人备份包')),
      );
      return;
    }
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.first;
    setState(() => _busy = true);
    try {
      var bytes = file.bytes;
      if ((bytes == null || bytes.isEmpty) &&
          (file.path?.isNotEmpty ?? false)) {
        bytes = await readLocalFileBytes(file.path!);
      }
      if (bytes == null || bytes.isEmpty) {
        throw const FormatException('无法读取所选备份文件内容');
      }
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('备份文件不是有效的 JSON 对象');
      }
      final res = await TavernApiClient.instance.postJson(
        '/api/auth/me/import-bundle',
        decoded,
      );
      // 同步合并恢复本地金句书签
      final rawBm = decoded['localBookmarks'];
      if (rawBm is Map) {
        final prefs = await SharedPreferences.getInstance();
        for (final entry in rawBm.entries) {
          final k = entry.key.toString();
          if (!k.startsWith('tavern_chat_bookmarks_')) continue;
          if (entry.value is List) {
            final cur = (prefs.getStringList(k) ?? const <String>[]).toSet();
            for (final id in entry.value as List) {
              final s = id?.toString().trim() ?? '';
              if (s.isNotEmpty) cur.add(s);
            }
            await prefs.setStringList(k, cur.toList());
          }
        }
      }
      // 刷新三大核心资产库
      await Future.wait([
        ref.read(characterListProvider.notifier).syncFromServer(),
        ref.read(worldbookLibraryProvider.notifier).syncFromServer(),
        ref.read(presetLibraryProvider.notifier).refresh(),
      ]);
      if (!mounted) return;
      final imp = res['imported'] is Map
          ? Map<String, dynamic>.from(res['imported'] as Map)
          : const <String, dynamic>{};
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '恢复完成：角色 +${imp['characters'] ?? 0}，世界书 +${imp['worldbooks'] ?? 0}，'
            '预设 +${imp['presets'] ?? 0}，身份 +${imp['personas'] ?? 0}（已存在项自动跳过）',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入恢复失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.cloud_sync_rounded, color: tokens.accent, size: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '个人资产一键整号备份 / 迁移',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                Text(
                  '打包导出自建角色、世界书、预设、身份与金句书签（不含密码/密钥），支持跨号恢复',
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('settings_personal_backup_export_btn'),
                      onPressed: _busy ? null : _exportBundle,
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('导出整号备份', style: TextStyle(fontSize: 12.2)),
                    ),
                    OutlinedButton.icon(
                      key: const Key('settings_personal_backup_import_btn'),
                      onPressed: _busy ? null : _importBundle,
                      icon: const Icon(Icons.upload_file_rounded, size: 16),
                      label: const Text('导入恢复', style: TextStyle(fontSize: 12.2)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
