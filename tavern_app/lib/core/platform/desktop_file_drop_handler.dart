import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../android_update.dart' show updateNavigatorKey;
import '../network/tavern_api_client.dart';
import '../theme/tavern_theme.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../../features/characters/data/mock_character_repository.dart';
import '../../features/characters/domain/portrait_media.dart';
import '../../features/plugins/presentation/plugin_controller.dart';
import '../../features/presets/presentation/preset_controller.dart';
import '../../features/worldbook/presentation/worldbook_controller.dart';
import 'desktop_file_io.dart';
import 'desktop_window_helper.dart';

/// 全局监听 Win32 原生全窗口文件拖拽（PNG 角色卡 / JSON 世界书与预设 / MP4·WebP·GIF·JPG 动态立绘与背景）。
class DesktopFileDropObserver extends ConsumerStatefulWidget {
  const DesktopFileDropObserver({
    super.key,
    required this.router,
    required this.child,
  });

  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<DesktopFileDropObserver> createState() =>
      _DesktopFileDropObserverState();
}

class _DesktopFileDropObserverState
    extends ConsumerState<DesktopFileDropObserver> {
  StreamSubscription<List<String>>? _sub;
  bool _handling = false;

  @override
  void initState() {
    super.initState();
    _sub = desktopDroppedFilesStream.listen(_handleDroppedPaths);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  String _basename(String path) {
    final norm = path.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }

  String? _activeChatCharacterId() {
    try {
      final loc = widget.router.routerDelegate.currentConfiguration.uri.path;
      if (loc.startsWith('/chat/')) {
        final id = loc.substring('/chat/'.length).split('/').first.trim();
        return id.isEmpty ? null : id;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _handleDroppedPaths(List<String> paths) async {
    if (_handling || paths.isEmpty || !mounted) return;
    if (!ref.read(authControllerProvider).isAuthenticated) return;
    final navCtx = updateNavigatorKey.currentState?.overlay?.context ??
        updateNavigatorKey.currentContext;
    if (navCtx == null || !navCtx.mounted) return;

    _handling = true;
    try {
      final path = paths.first;
      final fileName = _basename(path);
      final lower = fileName.toLowerCase();
      final bytes = await readLocalFileBytes(path);
      if (bytes == null || bytes.isEmpty || !navCtx.mounted) {
        return;
      }

      final activeCharId = _activeChatCharacterId();
      final isPng = lower.endsWith('.png');
      final isJson = lower.endsWith('.json');
      final isCharx = lower.endsWith('.charx');
      final isZip = lower.endsWith('.zip');
      final isScript = lower.endsWith('.js') || lower.endsWith('.mjs');
      final isMedia = lower.endsWith('.mp4') ||
          lower.endsWith('.webm') ||
          lower.endsWith('.webp') ||
          lower.endsWith('.gif') ||
          lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          isPng;

      if (!isJson && !isCharx && !isZip && !isScript && !isMedia) {
        ScaffoldMessenger.of(navCtx).showSnackBar(
          SnackBar(content: Text('暂不支持拖入该格式：$fileName')),
        );
        return;
      }

      await showDialog<void>(
        context: navCtx,
        builder: (ctx) => _DesktopDropActionDialog(
          fileName: fileName,
          fileSizeKb: (bytes.length / 1024).toStringAsFixed(1),
          isPng: isPng,
          isJson: isJson,
          isCharx: isCharx,
          isZip: isZip,
          isMedia: isMedia,
          activeCharId: activeCharId,
          onImportCard: () async {
            Navigator.of(ctx).pop();
            await _doImportCharacterCard(navCtx, bytes, fileName);
          },
          onInstallPlugin: (isZip || isJson || isScript)
              ? () async {
                  Navigator.of(ctx).pop();
                  await _doInstallPlugin(navCtx, bytes, fileName);
                }
              : null,
          onImportWorldbook: isJson
              ? () async {
                  Navigator.of(ctx).pop();
                  await _doImportWorldbookJson(navCtx, bytes, fileName);
                }
              : null,
          onImportPreset: isJson
              ? () async {
                  Navigator.of(ctx).pop();
                  await _doImportPresetJson(navCtx, bytes, fileName);
                }
              : null,
          onSetCharPortrait: (isMedia && activeCharId != null)
              ? () async {
                  Navigator.of(ctx).pop();
                  await _doUploadAndApplyMedia(
                    navCtx,
                    bytes,
                    fileName,
                    target: _DropMediaTarget.characterPortrait,
                    characterId: activeCharId,
                  );
                }
              : null,
          onSetChatBackground: (isMedia && activeCharId != null)
              ? () async {
                  Navigator.of(ctx).pop();
                  await _doUploadAndApplyMedia(
                    navCtx,
                    bytes,
                    fileName,
                    target: _DropMediaTarget.chatBackground,
                  );
                }
              : null,
          onSetHomeWallpaper: isMedia
              ? () async {
                  Navigator.of(ctx).pop();
                  await _doUploadAndApplyMedia(
                    navCtx,
                    bytes,
                    fileName,
                    target: _DropMediaTarget.homeWallpaper,
                  );
                }
              : null,
        ),
      );
    } finally {
      _handling = false;
    }
  }

  Future<void> _doImportCharacterCard(
    BuildContext ctx,
    Uint8List bytes,
    String fileName,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(ctx);
    messenger?.showSnackBar(
      SnackBar(content: Text('正在解析并导入角色卡「$fileName」…')),
    );
    try {
      final imported = await ref
          .read(characterListProvider.notifier)
          .importCharacterCardFileWithResult(bytes, filename: fileName);
      final name = imported.character.name;
      final wbNote = imported.hasCompanionWorldbook
          ? '，并同步导入配套世界书《${imported.worldbookTitle}》（${imported.worldbookEntries} 条设定）'
          : '至酒馆大厅！';
      messenger?.showSnackBar(
        SnackBar(content: Text('已成功导入角色卡「$name」$wbNote')),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('角色卡导入失败：$e')),
      );
    }
  }

  Future<void> _doImportWorldbookJson(
    BuildContext ctx,
    Uint8List bytes,
    String fileName,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(ctx);
    try {
      final text = utf8.decode(bytes, allowMalformed: true);
      final res = await TavernApiClient.instance.postJson(
        '/api/worldbooks/import',
        {
          'rawJson': text,
          'title': fileName.replaceAll(RegExp(r'\.json$', caseSensitive: false), ''),
        },
      );
      await ref.read(worldbookLibraryProvider.notifier).syncFromServer();
      final title = res['worldbook'] is Map
          ? (res['worldbook']['title']?.toString() ?? fileName)
          : fileName;
      messenger?.showSnackBar(
        SnackBar(content: Text('已导入世界书「$title」至我的书架！')),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('世界书导入失败：$e')),
      );
    }
  }

  Future<void> _doInstallPlugin(
    BuildContext ctx,
    Uint8List bytes,
    String fileName,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(ctx);
    messenger?.showSnackBar(
      SnackBar(content: Text('正在安装第三方插件或配置备份「$fileName」…')),
    );
    try {
      final result = await ref
          .read(pluginCenterProvider.notifier)
          .installFromFileDetailed(bytes, filename: fileName);
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            result.mergedIntoPlugin
                ? '已识别为设置备份，并自动合并至「${result.mergedPluginName ?? result.plugin.name}」配置中！'
                : '已安装第三方插件「${result.plugin.name}」（${result.plugin.runtimeLabel}）',
          ),
        ),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('插件安装失败：$e')),
      );
    }
  }

  Future<void> _doImportPresetJson(
    BuildContext ctx,
    Uint8List bytes,
    String fileName,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(ctx);
    try {
      final text = utf8.decode(bytes, allowMalformed: true);
      final fallbackName =
          fileName.replaceAll(RegExp(r'\.json$', caseSensitive: false), '');
      final created = await ref
          .read(presetLibraryProvider.notifier)
          .importPresetJson(text, customName: fallbackName);
      messenger?.showSnackBar(
        SnackBar(content: Text('已导入对话预设「${created.name}」！')),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('预设导入失败：$e')),
      );
    }
  }

  Future<void> _doUploadAndApplyMedia(
    BuildContext ctx,
    Uint8List bytes,
    String fileName, {
    required _DropMediaTarget target,
    String? characterId,
  }) async {
    final messenger = ScaffoldMessenger.maybeOf(ctx);
    messenger?.showSnackBar(
      SnackBar(content: Text('正在上传并应用「$fileName」…')),
    );
    try {
      final res = await TavernApiClient.instance
          .uploadPortraitMediaBytes(bytes, filename: fileName);
      final url = (res['portraitUrl'] ?? res['mediaUrl'] ?? '').toString();
      final pType = PortraitMediaTypeExt.fromApiValue(
        res['portraitType']?.toString(),
        fallbackUrl: url,
      );
      final meta = PortraitMediaMeta.fromJson(
        res['portraitMeta'] is Map<String, dynamic>
            ? res['portraitMeta'] as Map<String, dynamic>
            : null,
      );
      if (target == _DropMediaTarget.characterPortrait && characterId != null) {
        await ref.read(characterListProvider.notifier).updateCharacterPortrait(
              characterId,
              portraitUrl: url,
              portraitType: pType,
              portraitMeta: meta,
            );
        messenger?.showSnackBar(
          const SnackBar(content: Text('已将拖入文件设为当前角色动态立绘！')),
        );
      } else if (target == _DropMediaTarget.chatBackground) {
        ref.read(uiPreferencesProvider.notifier).setCustomChatBackground(
              url,
              meta: <String, dynamic>{
                'portraitType': pType.apiValue,
                'portraitMeta': meta.toJson(),
              },
            );
        messenger?.showSnackBar(
          const SnackBar(content: Text('已设为全局聊天室自定义背景！')),
        );
      } else {
        ref.read(uiPreferencesProvider.notifier).setCustomHomeBackground(
              url,
              meta: <String, dynamic>{
                'portraitType': pType.apiValue,
                'portraitMeta': meta.toJson(),
              },
            );
        messenger?.showSnackBar(
          const SnackBar(content: Text('已设为大厅首页自定义壁纸！')),
        );
      }
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('上传应用失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

enum _DropMediaTarget { characterPortrait, chatBackground, homeWallpaper }

class _DesktopDropActionDialog extends StatelessWidget {
  const _DesktopDropActionDialog({
    required this.fileName,
    required this.fileSizeKb,
    required this.isPng,
    required this.isJson,
    required this.isCharx,
    required this.isZip,
    required this.isMedia,
    required this.activeCharId,
    required this.onImportCard,
    this.onInstallPlugin,
    this.onImportWorldbook,
    this.onImportPreset,
    this.onSetCharPortrait,
    this.onSetChatBackground,
    this.onSetHomeWallpaper,
  });

  final String fileName;
  final String fileSizeKb;
  final bool isPng;
  final bool isJson;
  final bool isCharx;
  final bool isZip;
  final bool isMedia;
  final String? activeCharId;
  final VoidCallback onImportCard;
  final VoidCallback? onInstallPlugin;
  final VoidCallback? onImportWorldbook;
  final VoidCallback? onImportPreset;
  final VoidCallback? onSetCharPortrait;
  final VoidCallback? onSetChatBackground;
  final VoidCallback? onSetHomeWallpaper;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.file_download_done_rounded, color: tokens.accent),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '检测到拖入文件 · 选择导入方式',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: tokens.accent.withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '$fileName  ($fileSizeKb KB)',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.primaryText,
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (isPng || isJson || isCharx)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.icon(
                  onPressed: onImportCard,
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                  label: const Text('作为 SillyTavern 角色卡导入大厅（含配套世界书）'),
                ),
              ),
            if (onInstallPlugin != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.tonalIcon(
                  onPressed: onInstallPlugin,
                  icon: const Icon(Icons.extension_rounded, size: 18),
                  label: const Text('作为第三方酒馆插件安装（兼容 SillyTavern）'),
                ),
              ),
            if (onImportWorldbook != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: onImportWorldbook,
                  icon: const Icon(Icons.menu_book_rounded, size: 18),
                  label: const Text('作为世界书 JSON 导入书架'),
                ),
              ),
            if (onImportPreset != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: onImportPreset,
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('作为提示词预设 JSON 导入工坊'),
                ),
              ),
            if (onSetCharPortrait != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.tonalIcon(
                  onPressed: onSetCharPortrait,
                  icon: const Icon(Icons.portrait_rounded, size: 18),
                  label: const Text('设为当前角色立绘（支持动态 MP4/WebP/GIF）'),
                ),
              ),
            if (onSetChatBackground != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: onSetChatBackground,
                  icon: const Icon(Icons.wallpaper_rounded, size: 18),
                  label: const Text('设为全局聊天室背景'),
                ),
              ),
            if (onSetHomeWallpaper != null)
              OutlinedButton.icon(
                onPressed: onSetHomeWallpaper,
                icon: const Icon(Icons.photo_library_rounded, size: 18),
                label: const Text('设为大厅首页自定义壁纸'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
