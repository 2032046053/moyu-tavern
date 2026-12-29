import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../chat/presentation/chat_controller.dart';
import '../domain/prompt_preset.dart';
import 'preset_controller.dart';

/// 墨屿酒馆 · 提示词预设管理中心（Prompt Orchestration Pipeline + 采样参数包）
/// 支持：官方内置切换、拖拽排序、条目开关与编辑（含 Depth 深度注入）、采样参数精调、SillyTavern JSON 导入导出。
class PresetManagerScreen extends ConsumerStatefulWidget {
  const PresetManagerScreen({
    super.key,
    this.characterId,
    this.initialPresetId,
  });

  /// 若从某个角色聊天室进入，可一键将当前编辑/选中的预设应用到该会话
  final String? characterId;
  final String? initialPresetId;

  @override
  ConsumerState<PresetManagerScreen> createState() =>
      _PresetManagerScreenState();
}

class _PresetManagerScreenState extends ConsumerState<PresetManagerScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  PromptPresetModel? _editing;
  bool _dirty = false;
  bool _saving = false;
  bool _onlyEnabledEntries = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(presetLibraryProvider.notifier).refresh();
      if (!mounted) return;
      _selectInitial();
    });
  }

  void _selectInitial() {
    final lib = ref.read(presetLibraryProvider);
    final presets = lib.presets;
    if (presets.isEmpty) return;
    final targetId = widget.initialPresetId ??
        (widget.characterId != null
            ? ref.read(chatSessionProvider(widget.characterId!)).presetId
            : lib.defaultPresetId);
    final found = presets.firstWhere(
      (p) => p.id == targetId,
      orElse: () => presets.first,
    );
    setState(() {
      _editing = found;
      _dirty = false;
    });
  }

  Future<void> _setAsDefaultPreset(PromptPresetModel preset) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(presetLibraryProvider.notifier).setDefaultPreset(preset.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已将「${preset.name}」设为默认预设，后续新开会话自动使用'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('设置默认预设失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _selectPreset(PromptPresetModel preset) {
    setState(() {
      _editing = preset;
      _dirty = false;
    });
  }

  void _updateEditing(PromptPresetModel next) {
    setState(() {
      _editing = next;
      _dirty = true;
    });
  }

  Future<void> _saveCurrent({bool applyToChat = false}) async {
    final current = _editing;
    if (current == null || _saving) return;
    setState(() => _saving = true);
    try {
      final prevActivePresetId = widget.characterId != null
          ? ref.read(chatSessionProvider(widget.characterId!)).presetId
          : null;
      PromptPresetModel finalPreset = current;
      if (_dirty) {
        finalPreset =
            await ref.read(presetLibraryProvider.notifier).savePreset(current);
        setState(() {
          _editing = finalPreset;
          _dirty = false;
        });
      }
      final clonedActiveOfficial = widget.characterId != null &&
          current.isOfficial &&
          finalPreset.id != current.id &&
          prevActivePresetId == current.id;
      if ((applyToChat || clonedActiveOfficial) && widget.characterId != null) {
        await ref
            .read(chatSessionProvider(widget.characterId!).notifier)
            .updatePreset(finalPreset.id, presetName: finalPreset.name);
      } else if (widget.characterId != null &&
          prevActivePresetId == finalPreset.id) {
        await ref
            .read(chatSessionProvider(widget.characterId!).notifier)
            .refreshRemoteSession(silent: true, bypassThrottle: true);
      }
      if (!mounted) return;
      final msg = (applyToChat || clonedActiveOfficial) &&
              widget.characterId != null
          ? (clonedActiveOfficial
              ? '官方预设已另存为「${finalPreset.name}」并自动应用到当前会话'
              : '已应用预设「${finalPreset.name}」到当前会话')
          : (current.isOfficial && finalPreset.id != current.id
              ? '官方预设不可覆盖，已另存为「${finalPreset.name}」'
              : '已保存预设「${finalPreset.name}」');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openImportDialog() async {
    final nameCtrl = TextEditingController();
    final jsonCtrl = TextEditingController();
    bool importing = false;
    String? pickedFileJson;
    String? pickedFileName;
    int pickedFileBytes = 0;

    String formatSize(int bytes) {
      if (bytes >= 1024 * 1024) {
        return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
      }
      if (bytes >= 1024) {
        return '${(bytes / 1024).toStringAsFixed(1)} KB';
      }
      return '$bytes B';
    }

    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 580,
      builder: (sheetCtx) {
        final isDesktopModal = isTabletOrDesktopLayout(sheetCtx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final tokens = ctx.tavernTokens;
            final hasPickedFile =
                pickedFileJson != null && pickedFileJson!.isNotEmpty;
            return Padding(
              padding: EdgeInsets.only(
                bottom: isDesktopModal ? 0 : MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated,
                  borderRadius: isDesktopModal
                      ? BorderRadius.circular(24)
                      : const BorderRadius.vertical(top: Radius.circular(24)),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(
                      isDesktopModal ? 0.30 : 0.16,
                    ),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '导入 SillyTavern / 墨屿预设 JSON',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: importing
                                  ? null
                                  : () async {
                                      final picked =
                                          await FilePicker.platform.pickFiles(
                                        type: FileType.custom,
                                        allowedExtensions: ['json'],
                                        withData: true,
                                      );
                                      if (picked == null ||
                                          picked.files.isEmpty) {
                                        return;
                                      }
                                      final f = picked.files.first;
                                      final bytes = f.bytes;
                                      if (bytes == null || bytes.isEmpty) {
                                        return;
                                      }
                                      // 大文件直接保存在内存中直传后端，严禁塞进 TextField 导致 UI 卡死
                                      final decoded = utf8.decode(
                                        bytes,
                                        allowMalformed: true,
                                      );
                                      if (!ctx.mounted) return;
                                      setSheetState(() {
                                        pickedFileJson = decoded;
                                        pickedFileName = f.name;
                                        pickedFileBytes = bytes.length;
                                        if (nameCtrl.text.trim().isEmpty) {
                                          nameCtrl.text = f.name.replaceAll(
                                            RegExp(r'\.json$',
                                                caseSensitive: false),
                                            '',
                                          );
                                        }
                                      });
                                    },
                              icon: const Icon(Icons.upload_file_rounded,
                                  size: 16),
                              label: const Text('选择文件'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '支持超大型社区预设文件（零卡顿直传解析），自动识别 SillyTavern 的 prompts / prompt_order / 采样参数与深度注入。',
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: nameCtrl,
                          decoration: const InputDecoration(
                            labelText: '预设名称（留空则自动读取 JSON 内名称）',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (hasPickedFile)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent.withOpacityCompat(0.10),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: tokens.accent.withOpacityCompat(0.35),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.description_rounded,
                                  size: 20,
                                  color: tokens.accent,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        pickedFileName ?? '已选择预设文件.json',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      Text(
                                        '大小 ${formatSize(pickedFileBytes)} · 已就绪，点击下方按钮直接上传解析',
                                        style: TextStyle(
                                          fontSize: 12.6,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: '清除已选文件',
                                  onPressed: importing
                                      ? null
                                      : () => setSheetState(() {
                                            pickedFileJson = null;
                                            pickedFileName = null;
                                            pickedFileBytes = 0;
                                          }),
                                  icon: const Icon(Icons.close_rounded,
                                      size: 18),
                                ),
                              ],
                            ),
                          )
                        else
                          TextField(
                            controller: jsonCtrl,
                            maxLines: 7,
                            decoration: const InputDecoration(
                              labelText: '或直接粘贴中小型预设 JSON（大文件请点右上角「选择文件」）',
                              hintText:
                                  '{"prompts": [...], "prompt_order": [...]}',
                              border: OutlineInputBorder(),
                              alignLabelWithHint: true,
                            ),
                            style: const TextStyle(
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: importing
                                ? null
                                : () async {
                                    final payload = hasPickedFile
                                        ? pickedFileJson!.trim()
                                        : jsonCtrl.text.trim();
                                    if (payload.isEmpty) return;
                                    setSheetState(() => importing = true);
                                    try {
                                      final created = await ref
                                          .read(presetLibraryProvider.notifier)
                                          .importPresetJson(
                                            payload,
                                            customName: nameCtrl.text.trim(),
                                          );
                                      if (!sheetCtx.mounted) return;
                                      Navigator.pop(sheetCtx);
                                      _selectPreset(created);
                                      if (mounted) {
                                        final regexCount =
                                            created.sampling.regexScripts.length;
                                        final regexHint = regexCount > 0
                                            ? '，含 $regexCount 条正则'
                                            : '';
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            duration:
                                                const Duration(seconds: 5),
                                            persist: false,
                                            content: Text(
                                              '成功导入预设「${created.name}」（共 ${created.prompts.length} 条目$regexHint）',
                                            ),
                                            action: widget.characterId != null
                                                ? SnackBarAction(
                                                    label: '立即应用',
                                                    onPressed: () {
                                                      _selectPreset(created);
                                                      _saveCurrent(
                                                        applyToChat: true,
                                                      );
                                                    },
                                                  )
                                                : null,
                                          ),
                                        );
                                      }
                                    } catch (e) {
                                      if (ctx.mounted) {
                                        setSheetState(() => importing = false);
                                      }
                                      if (mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(content: Text('导入失败：$e')),
                                        );
                                      }
                                    }
                                  },
                            icon: importing
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.download_done_rounded,
                                    size: 18),
                            label: Text(importing ? '正在解析导入...' : '解析并导入预设'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openImportRegexDialog() async {
    final current = _editing;
    if (current == null) return;
    final jsonCtrl = TextEditingController();
    bool importing = false;
    bool replaceExisting = false;
    String? pickedFileJson;
    String? pickedFileName;
    int pickedFileBytes = 0;

    String formatSize(int bytes) {
      if (bytes >= 1024 * 1024) {
        return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
      }
      if (bytes >= 1024) {
        return '${(bytes / 1024).toStringAsFixed(1)} KB';
      }
      return '$bytes B';
    }

    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 580,
      builder: (sheetCtx) {
        final isDesktopModal = isTabletOrDesktopLayout(sheetCtx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final tokens = ctx.tavernTokens;
            final hasPickedFile =
                pickedFileJson != null && pickedFileJson!.isNotEmpty;
            return Padding(
              padding: EdgeInsets.only(
                bottom: isDesktopModal ? 0 : MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated,
                  borderRadius: isDesktopModal
                      ? BorderRadius.circular(24)
                      : const BorderRadius.vertical(top: Radius.circular(24)),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(
                      isDesktopModal ? 0.30 : 0.16,
                    ),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '导入 SillyTavern 正则脚本',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: importing
                                  ? null
                                  : () async {
                                      final picked =
                                          await FilePicker.platform.pickFiles(
                                        type: FileType.custom,
                                        allowedExtensions: ['json'],
                                        withData: true,
                                      );
                                      if (picked == null ||
                                          picked.files.isEmpty) {
                                        return;
                                      }
                                      final f = picked.files.first;
                                      final bytes = f.bytes;
                                      if (bytes == null || bytes.isEmpty) {
                                        return;
                                      }
                                      final decoded = utf8.decode(
                                        bytes,
                                        allowMalformed: true,
                                      );
                                      if (!ctx.mounted) return;
                                      setSheetState(() {
                                        pickedFileJson = decoded;
                                        pickedFileName = f.name;
                                        pickedFileBytes = bytes.length;
                                      });
                                    },
                              icon: const Icon(Icons.upload_file_rounded,
                                  size: 16),
                              label: const Text('选择文件'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '将绑定到当前预设「${current.name}」，支持单条 regex-*.json、正则数组，或直接从预设 / 角色卡 JSON 中提取正则。',
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (hasPickedFile)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accent.withOpacityCompat(0.10),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: tokens.accent.withOpacityCompat(0.35),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.code_rounded,
                                  size: 20,
                                  color: tokens.accent,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        pickedFileName ?? '已选择正则文件.json',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      Text(
                                        '大小 ${formatSize(pickedFileBytes)} · 已就绪，点击下方按钮导入',
                                        style: TextStyle(
                                          fontSize: 12.6,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: '清除已选文件',
                                  onPressed: importing
                                      ? null
                                      : () => setSheetState(() {
                                            pickedFileJson = null;
                                            pickedFileName = null;
                                            pickedFileBytes = 0;
                                          }),
                                  icon: const Icon(Icons.close_rounded,
                                      size: 18),
                                ),
                              ],
                            ),
                          )
                        else
                          TextField(
                            controller: jsonCtrl,
                            maxLines: 7,
                            decoration: const InputDecoration(
                              labelText: '或直接粘贴正则 JSON（大文件请点右上角「选择文件」）',
                              hintText:
                                  '{"scriptName": "隐藏思考", "findRegex": "/<thinking>[\\\\s\\\\S]*?<\\\\/thinking>/g", "replaceString": ""}',
                              border: OutlineInputBorder(),
                              alignLabelWithHint: true,
                            ),
                            style: const TextStyle(
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: replaceExisting,
                          onChanged: importing
                              ? null
                              : (v) => setSheetState(
                                  () => replaceExisting = v ?? false),
                          title: Text(
                            '覆盖当前预设已有的正则脚本（默认追加合并）',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: importing
                                ? null
                                : () async {
                                    final payload = hasPickedFile
                                        ? pickedFileJson!.trim()
                                        : jsonCtrl.text.trim();
                                    if (payload.isEmpty) return;
                                    setSheetState(() => importing = true);
                                    try {
                                      // 若当前预设存在未保存修改，先落盘保留后再导入正则，防止覆盖丢失修改
                                      PromptPresetModel targetPreset = current;
                                      if (_dirty) {
                                        targetPreset = await ref
                                            .read(presetLibraryProvider.notifier)
                                            .savePreset(current);
                                        if (mounted) {
                                          setState(() {
                                            _editing = targetPreset;
                                            _dirty = false;
                                          });
                                        }
                                      }
                                      final res = await ref
                                          .read(presetLibraryProvider.notifier)
                                          .importRegexJson(
                                            targetPreset.id,
                                            payload,
                                            replace: replaceExisting,
                                          );
                                      if (sheetCtx.mounted) {
                                        Navigator.pop(sheetCtx);
                                      }
                                      if (mounted) {
                                        _selectPreset(res.preset);
                                        final cloneNote = res.clonedFromOfficial
                                            ? '（官方预设已另存为个人副本）'
                                            : '';
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              '成功导入 ${res.importedCount} 条正则脚本$cloneNote',
                                            ),
                                          ),
                                        );
                                      }
                                    } catch (e) {
                                      if (ctx.mounted) {
                                        setSheetState(() => importing = false);
                                      }
                                      if (mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(content: Text('导入失败：$e')),
                                        );
                                      }
                                    }
                                  },
                            icon: importing
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.download_done_rounded,
                                    size: 18),
                            label: Text(importing ? '正在解析导入...' : '解析并绑定正则'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _exportCurrent() async {
    final current = _editing;
    if (current == null) return;
    try {
      final jsonStr =
          await ref.read(presetLibraryProvider.notifier).exportPresetJson(current);
      await Clipboard.setData(ClipboardData(text: jsonStr));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已将「${current.name}」的 JSON 配置复制到剪贴板'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
    }
  }

  Future<void> _openCreateCloneDialog() async {
    final nameCtrl = TextEditingController(
      text: _editing != null ? '${_editing!.name} 副本' : '我的自定义预设',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建 / 复制预设'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '新预设名称',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (ok != true || nameCtrl.text.trim().isEmpty) return;
    try {
      final created = await ref.read(presetLibraryProvider.notifier).createPreset(
            name: nameCtrl.text.trim(),
            cloneFromId: _editing?.id,
          );
      _selectPreset(created);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('创建失败：$e')),
      );
    }
  }

  Future<void> _openEntryEditor({int? index}) async {
    final current = _editing;
    if (current == null) return;
    final existing = index != null ? current.prompts[index] : null;
    final isSlot = existing?.isSlot ?? false;

    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final contentCtrl = TextEditingController(text: existing?.content ?? '');
    String role = existing?.role ?? 'system';
    int injPos = existing?.injectionPosition ?? 0;
    int injDepth = existing?.injectionDepth ?? 1;

    await showTavernAdaptiveModal<void>(
      context: context,
      desktopMaxWidth: 600,
      builder: (sheetCtx) {
        final isDesktopModal = isTabletOrDesktopLayout(sheetCtx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final tokens = ctx.tavernTokens;
            return Padding(
              padding: EdgeInsets.only(
                bottom: isDesktopModal ? 0 : MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated,
                  borderRadius: isDesktopModal
                      ? BorderRadius.circular(24)
                      : const BorderRadius.vertical(top: Radius.circular(24)),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(
                      isDesktopModal ? 0.30 : 0.16,
                    ),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                existing == null
                                    ? '添加自定义提示词条目'
                                    : (isSlot ? '调整系统插槽位置' : '编辑提示词条目'),
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            if (existing != null && !isSlot)
                              IconButton(
                                tooltip: '删除该条目',
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  color: Colors.redAccent,
                                ),
                                onPressed: () {
                                  final nextList = [...current.prompts]
                                    ..removeAt(index!);
                                  _updateEditing(
                                    current.copyWith(prompts: nextList),
                                  );
                                  Navigator.pop(sheetCtx);
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: nameCtrl,
                          enabled: !isSlot,
                          decoration: const InputDecoration(
                            labelText: '条目名称',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '消息角色 (Role)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: ['system', 'user', 'assistant'].map((r) {
                            return ChoiceChip(
                              label: Text(r.toUpperCase()),
                              selected: role == r,
                              onSelected: (_) => setSheetState(() => role = r),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '注入模式 (Position)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SegmentedButton<int>(
                          segments: const [
                            ButtonSegment(
                              value: 0,
                              label: Text('按列表相对顺序'),
                            ),
                            ButtonSegment(
                              value: 1,
                              label: Text('按深度 (Depth) 插入对话流'),
                            ),
                          ],
                          selected: {injPos},
                          onSelectionChanged: (s) =>
                              setSheetState(() => injPos = s.first),
                        ),
                        if (injPos == 1) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '插入深度 Depth = $injDepth（0=最末尾，1=最新用户消息之前）',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                              IconButton(
                                onPressed: injDepth > 0
                                    ? () => setSheetState(() => injDepth--)
                                    : null,
                                icon: const Icon(Icons.remove_circle_outline),
                              ),
                              Text(
                                '$injDepth',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              IconButton(
                                onPressed: injDepth < 20
                                    ? () => setSheetState(() => injDepth++)
                                    : null,
                                icon: const Icon(Icons.add_circle_outline),
                              ),
                            ],
                          ),
                        ],
                        if (!isSlot) ...[
                          const SizedBox(height: 12),
                          TextField(
                            controller: contentCtrl,
                            maxLines: 7,
                            decoration: const InputDecoration(
                              labelText: '提示词内容（支持 {{char}}、{{user}} 宏替换）',
                              border: OutlineInputBorder(),
                              alignLabelWithHint: true,
                            ),
                          ),
                        ] else ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: tokens.accent.withOpacityCompat(0.08),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '这是一个系统动态插槽（${existing?.identifier}），发送请求时会自动填入对应的角色设定、世界书或历史对话内容。',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () {
                              final finalName = nameCtrl.text.trim().isEmpty
                                  ? '自定义指令'
                                  : nameCtrl.text.trim();
                              final entry = PromptEntry(
                                identifier: existing?.identifier ??
                                    'custom_${DateTime.now().millisecondsSinceEpoch}',
                                name: finalName,
                                role: role,
                                enabled: existing?.enabled ?? true,
                                isSlot: isSlot,
                                injectionPosition: injPos,
                                injectionDepth: injPos == 1 ? injDepth : 0,
                                content: isSlot ? '' : contentCtrl.text,
                              );
                              final nextList = [...current.prompts];
                              if (index != null) {
                                nextList[index] = entry;
                              } else {
                                nextList.add(entry);
                              }
                              _updateEditing(
                                current.copyWith(prompts: nextList),
                              );
                              Navigator.pop(sheetCtx);
                            },
                            child: const Text('确认修改'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDesktopPresetSidebar(
    TavernThemeTokens tokens,
    List<PromptPresetModel> presets,
    PromptPresetModel current,
  ) {
    return Container(
      width: 258,
      decoration: BoxDecoration(
        color: tokens.scaffoldBg.withOpacityCompat(tokens.isDark ? 0.34 : 0.42),
        border: Border(
          right: BorderSide(color: tokens.glassBorder.withOpacityCompat(0.8)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 14, 10),
            child: Row(
              children: [
                Text(
                  '预设目录库',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.accent.withOpacityCompat(0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${presets.length}',
                    style: TextStyle(
                      fontSize: 11.6,
                      fontWeight: FontWeight.w700,
                      color: tokens.accent,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
              itemCount: presets.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, idx) {
                final p = presets[idx];
                final isSelected = p.id == current.id;
                return Material(
                  color: isSelected
                      ? tokens.accent.withOpacityCompat(
                          tokens.isDark ? 0.20 : 0.12,
                        )
                      : tokens.surfaceElevated.withOpacityCompat(
                          tokens.isDark ? 0.65 : 0.80,
                        ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: isSelected
                          ? tokens.accent.withOpacityCompat(0.55)
                          : tokens.glassBorder,
                      width: isSelected ? 1.4 : 1.0,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _selectPreset(p),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: (p.isOfficial
                                          ? tokens.accent
                                          : const Color(0xFF8B5CF6))
                                      .withOpacityCompat(0.16),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  p.isOfficial ? '官方' : '我的',
                                  style: TextStyle(
                                    fontSize: 11.0,
                                    fontWeight: FontWeight.w800,
                                    color: p.isOfficial
                                        ? tokens.accent
                                        : const Color(0xFF8B5CF6),
                                  ),
                                ),
                              ),
                              if (p.id ==
                                  ref.watch(presetLibraryProvider).defaultPresetId) ...[
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF59E0B)
                                        .withOpacityCompat(0.18),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text(
                                    '默认',
                                    style: TextStyle(
                                      fontSize: 10.6,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFFF59E0B),
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  p.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: isSelected
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              Tooltip(
                                message: p.id ==
                                        ref
                                            .watch(presetLibraryProvider)
                                            .defaultPresetId
                                    ? '当前全局默认预设'
                                    : '设为默认预设',
                                child: InkWell(
                                  key: Key('preset_star_default_${p.id}'),
                                  borderRadius: BorderRadius.circular(999),
                                  onTap: p.id ==
                                          ref
                                              .watch(presetLibraryProvider)
                                              .defaultPresetId
                                      ? null
                                      : () => _setAsDefaultPreset(p),
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(
                                      p.id ==
                                              ref
                                                  .watch(presetLibraryProvider)
                                                  .defaultPresetId
                                          ? Icons.star_rounded
                                          : Icons.star_border_rounded,
                                      size: 16,
                                      color: p.id ==
                                              ref
                                                  .watch(presetLibraryProvider)
                                                  .defaultPresetId
                                          ? const Color(0xFFF59E0B)
                                          : tokens.secondaryText,
                                    ),
                                  ),
                                ),
                              ),
                              if (!p.isOfficial)
                                Tooltip(
                                  message: '删除此自定义预设',
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(999),
                                    onTap: () async {
                                      await ref
                                          .read(presetLibraryProvider.notifier)
                                          .deletePreset(p.id);
                                      if (!mounted) return;
                                      final remaining = ref
                                          .read(presetLibraryProvider)
                                          .presets;
                                      if (remaining.isNotEmpty) {
                                        _selectPreset(remaining.first);
                                      }
                                    },
                                    child: const Padding(
                                      padding: EdgeInsets.all(4),
                                      child: Icon(
                                        Icons.delete_outline_rounded,
                                        size: 16,
                                        color: Colors.redAccent,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          if (p.description.isNotEmpty) ...[
                            const SizedBox(height: 5),
                            Text(
                              p.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.2,
                                height: 1.35,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                          const SizedBox(height: 6),
                          Text(
                            '${p.prompts.length} 条目 · ${p.sampling.regexScripts.length} 正则 · T=${p.sampling.temperature.toStringAsFixed(1)}',
                            style: TextStyle(
                              fontSize: 11.6,
                              color: isSelected
                                  ? tokens.accent
                                  : tokens.secondaryText,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: tokens.accent,
                side: BorderSide(
                  color: tokens.accent.withOpacityCompat(0.45),
                ),
                padding: const EdgeInsets.symmetric(vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: _openCreateCloneDialog,
              icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
              label: const Text(
                '新建 / 复制预设',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final libState = ref.watch(presetLibraryProvider);
    final presets = libState.presets;
    final current = _editing ?? (presets.isNotEmpty ? presets.first : null);
    final isDesktop = isDesktopTavernLayout(context);

    if (isDesktop) {
      final viewportW = MediaQuery.sizeOf(context).width;
      final splitThreeColumns = viewportW >= 1180;

      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1280,
          stageKey: const Key('desktop_preset_manager_stage'),
          title: '提示词预设中心 (Preset)',
          subtitle: current != null && current.description.isNotEmpty
              ? '当前编辑「${current.name}」 · ${current.description}'
              : '可视编排 Prompt 管道 · 深度注入 · SillyTavern 正则脚本与采样参数调校',
          glyph: TavernVectorGlyph.preset,
          actions: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                side: BorderSide(color: tokens.glassBorder),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: _openImportRegexDialog,
              icon: const Icon(Icons.filter_alt_outlined, size: 15),
              label: const Text(
                '导入正则',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: tokens.accent,
                side: BorderSide(
                  color: tokens.accent.withOpacityCompat(0.45),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: _openImportDialog,
              icon: const Icon(Icons.file_upload_outlined, size: 15),
              label: const Text(
                '导入预设 JSON',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              tooltip: '导出 JSON 到剪贴板',
              onPressed: _exportCurrent,
              icon: const Icon(Icons.ios_share_rounded, size: 19),
            ),
          ],
          footer: current == null
              ? null
              : Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: (_dirty ? Colors.amber : tokens.accent)
                                .withOpacityCompat(0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _dirty
                                ? '● 有未保存的编排/参数改动'
                                : '当前预设：${current.name}（${current.prompts.length} 条目 / ${current.sampling.regexScripts.length} 正则）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color:
                                  _dirty ? Colors.amber.shade700 : tokens.accent,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      key: const Key('preset_set_default_btn'),
                      onPressed: (_saving ||
                              current.id == libState.defaultPresetId)
                          ? null
                          : () => _setAsDefaultPreset(current),
                      icon: Icon(
                        current.id == libState.defaultPresetId
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        size: 16,
                        color: current.id == libState.defaultPresetId
                            ? const Color(0xFFF59E0B)
                            : null,
                      ),
                      label: Text(
                        current.id == libState.defaultPresetId
                            ? '当前默认预设'
                            : '设为默认预设',
                      ),
                    ),
                    const SizedBox(width: 10),
                    if (_dirty)
                      OutlinedButton.icon(
                        onPressed: _saving
                            ? null
                            : () => _saveCurrent(applyToChat: false),
                        icon: const Icon(Icons.save_outlined, size: 16),
                        label: Text(
                          current.isOfficial ? '另存为我的预设' : '保存修改',
                        ),
                      ),
                    if (_dirty && widget.characterId != null)
                      const SizedBox(width: 10),
                    if (widget.characterId != null)
                      FilledButton.icon(
                        onPressed: _saving
                            ? null
                            : () => _saveCurrent(applyToChat: true),
                        icon: const Icon(
                          Icons.check_circle_outline,
                          size: 16,
                        ),
                        label: Text(
                          _dirty ? '保存并应用到当前会话' : '应用到当前会话',
                        ),
                      )
                    else if (!_dirty)
                      FilledButton.tonalIcon(
                        onPressed: _openImportDialog,
                        icon: const Icon(Icons.file_upload_outlined, size: 16),
                        label: const Text('导入 SillyTavern 预设 JSON'),
                      ),
                  ],
                ),
          child: current == null
              ? const Center(child: CircularProgressIndicator())
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildDesktopPresetSidebar(tokens, presets, current),
                    if (splitThreeColumns) ...[
                      Expanded(
                        flex: 12,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.view_stream_rounded,
                                    size: 16,
                                    color: tokens.accent,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Prompt 编排管道',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: _buildPromptPipelineTab(
                                tokens,
                                current,
                                showJumpToRegexTab: false,
                              ),
                            ),
                          ],
                        ),
                      ),
                      VerticalDivider(
                        width: 1,
                        thickness: 1,
                        color: tokens.glassBorder.withOpacityCompat(0.8),
                      ),
                      Expanded(
                        flex: 9,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.tune_rounded,
                                    size: 16,
                                    color: tokens.accent,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '采样参数与正则净化',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: _buildSamplingTab(tokens, current),
                            ),
                          ],
                        ),
                      ),
                    ] else
                      Expanded(
                        child: Column(
                          children: [
                            TabBar(
                              controller: _tabController,
                              labelColor: tokens.accent,
                              unselectedLabelColor: tokens.secondaryText,
                              indicatorColor: tokens.accent,
                              tabs: const [
                                Tab(text: 'Prompt 编排管道'),
                                Tab(text: '采样参数与正则'),
                              ],
                            ),
                            Expanded(
                              child: TabBarView(
                                controller: _tabController,
                                children: [
                                  _buildPromptPipelineTab(tokens, current),
                                  _buildSamplingTab(tokens, current),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        backgroundColor: tokens.surfaceElevated,
        foregroundColor: tokens.primaryText,
        elevation: 0,
        title: const Text(
          '提示词预设中心 (Preset)',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: '导入 SillyTavern 正则 JSON',
            onPressed: _openImportRegexDialog,
            icon: const Icon(Icons.filter_alt_outlined),
          ),
          IconButton(
            tooltip: '导入 SillyTavern JSON',
            onPressed: _openImportDialog,
            icon: const Icon(Icons.file_upload_outlined),
          ),
          IconButton(
            tooltip: '导出 JSON 到剪贴板',
            onPressed: _exportCurrent,
            icon: const Icon(Icons.ios_share_rounded),
          ),
          IconButton(
            tooltip: '新建 / 复制当前预设',
            onPressed: _openCreateCloneDialog,
            icon: const Icon(Icons.add_circle_outline_rounded),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          labelColor: tokens.accent,
          unselectedLabelColor: tokens.secondaryText,
          indicatorColor: tokens.accent,
          tabs: const [
            Tab(text: 'Prompt 编排管道'),
            Tab(text: '采样参数与正则'),
          ],
        ),
      ),
      body: current == null
          ? const Center(child: CircularProgressIndicator())
          : TavernTabletContentConstraint(
              maxWidth: 760,
              horizontalPadding: 12,
              child: Column(
              children: [
                // 顶部预设选择器条
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  color: tokens.surfaceElevated,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              key: ValueKey(current.id),
                              initialValue: presets.any((p) => p.id == current.id)
                                  ? current.id
                                  : presets.first.id,
                              isExpanded: true,
                              dropdownColor: tokens.surfaceElevated,
                              borderRadius: BorderRadius.circular(14),
                              style: TextStyle(
                                color: tokens.primaryText,
                                fontSize: 13.8,
                              ),
                              decoration: InputDecoration(
                                labelText: '当前编辑预设',
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              items: presets.map((p) {
                                final isDef = p.id ==
                                    ref
                                        .watch(presetLibraryProvider)
                                        .defaultPresetId;
                                return DropdownMenuItem<String>(
                                  value: p.id,
                                  child: Text(
                                    '${isDef ? "★ " : ""}${p.isOfficial ? "[官方] " : "[我的] "}${p.name}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              }).toList(),
                              onChanged: (id) {
                                if (id == null) return;
                                final target =
                                    presets.firstWhere((p) => p.id == id);
                                _selectPreset(target);
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            key: const Key('preset_set_default_btn'),
                            tooltip: current.id ==
                                    ref
                                        .watch(presetLibraryProvider)
                                        .defaultPresetId
                                ? '当前全局默认预设'
                                : '将此预设设为全局默认',
                            onPressed: (_saving ||
                                    current.id ==
                                        ref
                                            .watch(presetLibraryProvider)
                                            .defaultPresetId)
                                ? null
                                : () => _setAsDefaultPreset(current),
                            icon: Icon(
                              current.id ==
                                      ref
                                          .watch(presetLibraryProvider)
                                          .defaultPresetId
                                  ? Icons.star_rounded
                                  : Icons.star_border_rounded,
                              color: current.id ==
                                      ref
                                          .watch(presetLibraryProvider)
                                          .defaultPresetId
                                  ? const Color(0xFFF59E0B)
                                  : tokens.secondaryText,
                            ),
                          ),
                          if (!current.isOfficial) ...[
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: '删除此自定义预设',
                              onPressed: () async {
                                await ref
                                    .read(presetLibraryProvider.notifier)
                                    .deletePreset(current.id);
                                if (!mounted) return;
                                final remaining =
                                    ref.read(presetLibraryProvider).presets;
                                if (remaining.isNotEmpty) {
                                  _selectPreset(remaining.first);
                                }
                              },
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                color: Colors.redAccent,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (current.description.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          current.description,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildPromptPipelineTab(tokens, current),
                      _buildSamplingTab(tokens, current),
                    ],
                  ),
                ),
                // 底部保存 / 应用操作栏
                SafeArea(
                  top: false,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated,
                      border: Border(
                        top: BorderSide(color: tokens.glassBorder),
                      ),
                    ),
                    child: Row(
                      children: [
                        if (_dirty)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _saving
                                  ? null
                                  : () => _saveCurrent(applyToChat: false),
                              icon: const Icon(Icons.save_outlined, size: 17),
                              label: Text(
                                current.isOfficial ? '另存为我的预设' : '保存修改',
                              ),
                            ),
                          ),
                        if (_dirty && widget.characterId != null)
                          const SizedBox(width: 10),
                        if (widget.characterId != null)
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _saving
                                  ? null
                                  : () => _saveCurrent(applyToChat: true),
                              icon: const Icon(Icons.check_circle_outline,
                                  size: 17),
                              label: Text(
                                _dirty ? '保存并应用到当前会话' : '应用到当前会话',
                              ),
                            ),
                          )
                        else if (!_dirty)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _openImportDialog,
                              icon: const Icon(Icons.file_upload_outlined,
                                  size: 17),
                              label: const Text('导入 SillyTavern 预设 JSON'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            ),
    );
  }

  Widget _buildPromptPipelineTab(
    TavernThemeTokens tokens,
    PromptPresetModel current, {
    bool showJumpToRegexTab = true,
  }) {
    final entries = current.prompts;
    final enabledCount = entries.where((e) => e.enabled).length;
    final visibleIndices = <int>[
      for (var i = 0; i < entries.length; i++)
        if (!_onlyEnabledEntries || entries[i].enabled) i,
    ];
    return Column(
      children: [
        // KV-Cache 提示条 + 超长预设筛选栏
        Container(
          margin: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.accent.withOpacityCompat(0.09),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.accent.withOpacityCompat(0.25)),
          ),
          child: Row(
            children: [
              Icon(Icons.bolt_rounded, size: 16, color: tokens.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '长按拖拽可调顺序：静态设定排在「历史对话插槽」上方自动锁定 KV Cache；动态指令/破甲建议用 Depth 0~2 后置注入。',
                  style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 4),
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: Text(
                        '全部条目 (${entries.length})',
                        style: const TextStyle(fontSize: 12.6),
                      ),
                      selected: !_onlyEnabledEntries,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          setState(() => _onlyEnabledEntries = false),
                    ),
                    ChoiceChip(
                      label: Text(
                        '仅看已启用 ($enabledCount)',
                        style: const TextStyle(fontSize: 12.6),
                      ),
                      selected: _onlyEnabledEntries,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          setState(() => _onlyEnabledEntries = true),
                    ),
                  ],
                ),
                if (showJumpToRegexTab)
                  ActionChip(
                    avatar: Icon(
                      Icons.filter_alt_outlined,
                      size: 14,
                      color: tokens.accent,
                    ),
                    label: Text(
                      '正则 (${current.sampling.regexScripts.length})',
                      style: const TextStyle(fontSize: 12.6),
                    ),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      if (current.sampling.regexScripts.isEmpty) {
                        _openImportRegexDialog();
                      } else {
                        _tabController.animateTo(1);
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: ReorderableListView.builder(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 80),
            itemCount: visibleIndices.length,
            onReorder: (oldPos, newPos) {
              if (newPos > oldPos) newPos -= 1;
              final realOld = visibleIndices[oldPos];
              final realNew = visibleIndices[newPos];
              final list = [...entries];
              final item = list.removeAt(realOld);
              list.insert(realNew, item);
              _updateEditing(current.copyWith(prompts: list));
            },
            itemBuilder: (context, viewIdx) {
              final index = visibleIndices[viewIdx];
              final e = entries[index];
              final roleColor = switch (e.role) {
                'user' => const Color(0xFF00A1D6),
                'assistant' => const Color(0xFF8B5CF6),
                _ => tokens.accent,
              };
              return Card(
                key: ValueKey('${e.identifier}_$index'),
                margin: const EdgeInsets.only(bottom: 8),
                color: e.enabled
                    ? tokens.surfaceElevated
                    : tokens.surfaceElevated.withOpacityCompat(0.55),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: e.isSlot
                        ? tokens.accent.withOpacityCompat(0.35)
                        : tokens.glassBorder,
                  ),
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.fromLTRB(10, 4, 8, 4),
                  onTap: () => _openEntryEditor(index: index),
                  leading: ReorderableDragStartListener(
                    index: viewIdx,
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      color: tokens.secondaryText,
                    ),
                  ),
                  title: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: roleColor.withOpacityCompat(0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          e.role == 'system'
                              ? 'SYS'
                              : (e.role == 'user' ? 'USR' : 'AST'),
                          style: TextStyle(
                            fontSize: 11.6,
                            fontWeight: FontWeight.w700,
                            color: roleColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          e.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: e.enabled
                                ? tokens.primaryText
                                : tokens.secondaryText,
                          ),
                        ),
                      ),
                    ],
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: (e.isSlot
                                    ? Colors.teal
                                    : Colors.blueGrey)
                                .withOpacityCompat(0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            e.isSlot ? '系统插槽' : '自定义提示词',
                            style: TextStyle(
                              fontSize: 11.6,
                              color: e.isSlot
                                  ? Colors.teal
                                  : tokens.secondaryText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: (e.injectionPosition == 1
                                    ? Colors.deepOrange
                                    : tokens.accent)
                                .withOpacityCompat(0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            e.injectionPosition == 1
                                ? '深度注入 @D${e.injectionDepth}'
                                : '相对顺序',
                            style: TextStyle(
                              fontSize: 11.6,
                              color: e.injectionPosition == 1
                                  ? Colors.deepOrange
                                  : tokens.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  trailing: Switch(
                    value: e.enabled,
                    activeColor: tokens.accent,
                    onChanged: (val) {
                      final list = [...entries];
                      list[index] = e.copyWith(enabled: val);
                      _updateEditing(current.copyWith(prompts: list));
                    },
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _openEntryEditor(),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加自定义提示词条目（文风 / 破甲 / 思维链）'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSamplingTab(
    TavernThemeTokens tokens,
    PromptPresetModel current,
  ) {
    final s = current.sampling;

    Widget sliderTile({
      required String title,
      required String subtitle,
      required String valueText,
      required double value,
      required double min,
      required double max,
      required int divisions,
      required ValueChanged<double> onChanged,
    }) {
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: tokens.glassBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                Text(
                  valueText,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.accent,
                  ),
                ),
              ],
            ),
            Text(
              subtitle,
              style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
            ),
            Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              activeColor: tokens.accent,
              onChanged: onChanged,
            ),
          ],
        ),
      );
    }

    final regexScripts = s.regexScripts;
    final activeRegexCount =
        regexScripts.where((r) => r['disabled'] != true).length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        // 预设正则脚本管理与独立导入卡片
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.accent.withOpacityCompat(0.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.filter_alt_rounded,
                      size: 18, color: tokens.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '预设正则脚本 ($activeRegexCount / ${regexScripts.length})',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('preset_regex_sandbox_btn'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                    ),
                    onPressed: () => _openRegexSandboxDialog(regexScripts),
                    icon: const Icon(Icons.science_outlined, size: 15),
                    label: const Text('调试沙盒', style: TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                    ),
                    onPressed: _openImportRegexDialog,
                    icon: const Icon(Icons.upload_file_rounded, size: 15),
                    label: const Text('导入正则 JSON',
                        style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '用于自动隐藏思维链 / 合理性审查或提取纯净正文。支持单独导入 SillyTavern 的 regex-*.json 文件。',
                style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
              ),
              if (regexScripts.isEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '当前预设暂无正则脚本。若你的预设配套了独立正则文件，点击右上角「导入正则 JSON」即可绑定。',
                  style: TextStyle(
                    fontSize: 12.6,
                    fontStyle: FontStyle.italic,
                    color: tokens.secondaryText,
                  ),
                ),
              ] else ...[
                const SizedBox(height: 10),
                for (var i = 0; i < regexScripts.length; i++) ...[
                  Builder(
                    builder: (context) {
                      final script = regexScripts[i];
                      final enabled = script['disabled'] != true;
                      final title = (script['scriptName']?.toString() ?? '')
                              .trim()
                              .isNotEmpty
                          ? script['scriptName'].toString().trim()
                          : '正则规则 #${i + 1}';
                      final findExpr =
                          script['findRegex']?.toString() ?? '';
                      final scopeLabel = script['markdownOnly'] == true
                          ? '仅显示'
                          : (script['promptOnly'] == true ? '仅提示词' : '显示+历史');
                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                        decoration: BoxDecoration(
                          color: tokens.scaffoldBg.withOpacityCompat(0.55),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: enabled
                                                ? tokens.primaryText
                                                : tokens.secondaryText,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: tokens.accent
                                              .withOpacityCompat(0.12),
                                          borderRadius:
                                              BorderRadius.circular(5),
                                        ),
                                        child: Text(
                                          scopeLabel,
                                          style: TextStyle(
                                            fontSize: 11.6,
                                            color: tokens.accent,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    findExpr,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontFamily: 'monospace',
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch.adaptive(
                              value: enabled,
                              activeThumbColor: tokens.accent,
                              onChanged: (val) {
                                final next = [
                                  for (var j = 0; j < regexScripts.length; j++)
                                    j == i
                                        ? {
                                            ...regexScripts[j],
                                            'disabled': !val,
                                          }
                                        : regexScripts[j],
                                ];
                                _updateEditing(
                                  current.copyWith(
                                    sampling: s.copyWith(regexScripts: next),
                                  ),
                                );
                              },
                            ),
                            IconButton(
                              tooltip: '删除此正则',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.delete_outline_rounded,
                                  size: 18, color: Colors.redAccent),
                              onPressed: () {
                                final next = [...regexScripts]..removeAt(i);
                                _updateEditing(
                                  current.copyWith(
                                    sampling: s.copyWith(regexScripts: next),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ],
            ],
          ),
        ),
        sliderTile(
          title: '温度 (Temperature)',
          subtitle: '越高文风越发散富有创造力；越低越严谨稳定',
          valueText: s.temperature.toStringAsFixed(2),
          value: s.temperature,
          min: 0.0,
          max: 2.0,
          divisions: 40,
          onChanged: (v) => _updateEditing(
            current.copyWith(sampling: s.copyWith(temperature: v)),
          ),
        ),
        sliderTile(
          title: '核采样 (Top P)',
          subtitle: '控制候选词概率截断范围，推荐 0.85 ~ 0.98',
          valueText: s.topP.toStringAsFixed(2),
          value: s.topP,
          min: 0.1,
          max: 1.0,
          divisions: 18,
          onChanged: (v) => _updateEditing(
            current.copyWith(sampling: s.copyWith(topP: v)),
          ),
        ),
        Container(
          key: const Key('preset_max_tokens_card'),
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '最大回复长度 (Max Tokens)',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  InkWell(
                    key: const Key('preset_max_tokens_edit_btn'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _openMaxTokensInputDialog(current),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.14),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: tokens.accent.withOpacityCompat(0.35),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${s.maxTokens}',
                            key: const Key('preset_max_tokens_value_text'),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: tokens.accent,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.edit_rounded,
                            size: 13,
                            color: tokens.accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                '单次回复允许生成的最大 Token 上限（支持最高 65536，长思维链预设建议 8192~32768；点击右上角数值可精确输入）',
                style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
              ),
              Slider(
                key: const Key('preset_max_tokens_slider'),
                value: s.maxTokens.toDouble().clamp(256.0, 65536.0),
                min: 256,
                max: 65536,
                divisions: 255,
                activeColor: tokens.accent,
                onChanged: (v) => _updateEditing(
                  current.copyWith(
                    sampling: s.copyWith(
                      maxTokens: ((v / 256).round() * 256).clamp(128, 65536),
                    ),
                  ),
                ),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final presetVal in const [
                    (2048, '2K'),
                    (4096, '4K'),
                    (8192, '8K'),
                    (16384, '16K'),
                    (30000, '30000'),
                    (32768, '32K'),
                    (65536, '64K'),
                  ])
                    ChoiceChip(
                      key: Key('preset_max_tokens_chip_${presetVal.$1}'),
                      selected: s.maxTokens == presetVal.$1,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(
                        presetVal.$2,
                        style: const TextStyle(fontSize: 11.8),
                      ),
                      onSelected: (_) => _updateEditing(
                        current.copyWith(
                          sampling: s.copyWith(maxTokens: presetVal.$1),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        sliderTile(
          title: '存在惩罚 (Presence Penalty)',
          subtitle: '适度提高可减少模型反复车轱辘话，鼓励引入新意象',
          valueText: s.presencePenalty.toStringAsFixed(2),
          value: s.presencePenalty,
          min: -1.0,
          max: 1.5,
          divisions: 50,
          onChanged: (v) => _updateEditing(
            current.copyWith(sampling: s.copyWith(presencePenalty: v)),
          ),
        ),
        sliderTile(
          title: '频率惩罚 (Frequency Penalty)',
          subtitle: '降低高频词组重复出现概率',
          valueText: s.frequencyPenalty.toStringAsFixed(2),
          value: s.frequencyPenalty,
          min: -1.0,
          max: 1.5,
          divisions: 50,
          onChanged: (v) => _updateEditing(
            current.copyWith(sampling: s.copyWith(frequencyPenalty: v)),
          ),
        ),
        sliderTile(
          title: 'Top K（0 = 不启用）',
          subtitle: '仅部分模型/中转支持（如 Claude / Gemini / OpenRouter）',
          valueText: '${s.topK}',
          value: s.topK.toDouble(),
          min: 0,
          max: 120,
          divisions: 24,
          onChanged: (v) => _updateEditing(
            current.copyWith(sampling: s.copyWith(topK: v.round())),
          ),
        ),
        Container(
          key: const Key('preset_thinking_effort_card'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.psychology_rounded,
                    size: 17,
                    color: tokens.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '预设默认思考档位 (Reasoning Effort)',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '可随预设保存默认思考深度；在聊天侧边栏中仍可针对单会话临时覆盖',
                style: TextStyle(fontSize: 12, color: tokens.secondaryText),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final gear in const [
                    ('follow', '', '跟随模型默认'),
                    ('disable', 'none', '关闭思考'),
                    ('control', 'minimal', '极速'),
                    ('control', 'low', '低'),
                    ('control', 'medium', '中'),
                    ('control', 'high', '高'),
                    ('control', 'xhigh', '极高'),
                  ])
                    ChoiceChip(
                      key: Key(
                        'preset_thinking_gear_${gear.$1 == 'control' ? gear.$2 : gear.$1}',
                      ),
                      selected: (s.thinkingMode ?? 'follow') == gear.$1 &&
                          (gear.$1 != 'control' ||
                              (s.reasoningEffort ?? 'medium') == gear.$2),
                      label: Text(gear.$3),
                      onSelected: (_) {
                        if (gear.$1 == 'follow') {
                          _updateEditing(
                            current.copyWith(
                              sampling: s.copyWith(
                                thinkingMode: 'follow',
                                clearReasoningEffort: true,
                                clearThinkingBudget: true,
                              ),
                            ),
                          );
                        } else if (gear.$1 == 'disable') {
                          _updateEditing(
                            current.copyWith(
                              sampling: s.copyWith(
                                thinkingMode: 'disable',
                                reasoningEffort: 'none',
                                thinkingBudget: 0,
                              ),
                            ),
                          );
                        } else {
                          _updateEditing(
                            current.copyWith(
                              sampling: s.copyWith(
                                thinkingMode: 'control',
                                reasoningEffort: gear.$2,
                                clearThinkingBudget: s.thinkingBudget == 0,
                              ),
                            ),
                          );
                        }
                      },
                    ),
                ],
              ),
              if ((s.thinkingMode ?? 'follow') == 'control') ...[
                const SizedBox(height: 10),
                Text(
                  '可选思考 Token 预算（Thinking Budget，适配 Gemini / Claude）',
                  style: TextStyle(fontSize: 11.8, color: tokens.secondaryText),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final b in const [
                      (null, '自动随档位'),
                      (2048, '2K'),
                      (4096, '4K'),
                      (8192, '8K'),
                      (16384, '16K'),
                      (32768, '32K'),
                      (65536, '64K'),
                    ])
                      ChoiceChip(
                        selected: s.thinkingBudget == b.$1,
                        label: Text(b.$2),
                        onSelected: (_) => _updateEditing(
                          current.copyWith(
                            sampling: b.$1 == null
                                ? s.copyWith(clearThinkingBudget: true)
                                : s.copyWith(thinkingBudget: b.$1),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Material(
          color: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: tokens.glassBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: SwitchListTile(
            title: Text(
              '中转兼容：中间 System 消息降级为 User',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: tokens.primaryText,
              ),
            ),
            subtitle: Text(
              '若上游接口禁止对话中间出现 role: system，开启后自动包裹 [System Note] 转为 user 发送（Gemini 系列默认已自动兼容）。',
              style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
            ),
            value: s.squashMidSystem,
            activeColor: tokens.accent,
            onChanged: (val) => _updateEditing(
              current.copyWith(sampling: s.copyWith(squashMidSystem: val)),
            ),
          ),
        ),
      ],
    );
  }

  /// 精确输入最大回复长度（支持 128 ~ 65536 任意整数，如 30000 不被步长取整）
  Future<void> _openMaxTokensInputDialog(PromptPresetModel current) async {
    final s = current.sampling;
    final result = await showDialog<int>(
      context: context,
      builder: (_) => _MaxTokensInputDialog(initialValue: s.maxTokens),
    );
    if (result != null && mounted) {
      _updateEditing(
        current.copyWith(sampling: s.copyWith(maxTokens: result)),
      );
    }
  }

  /// 阶段 C：正则实时调试沙盒（所见即所得测试当前预设的全部启用正则脚本）
  void _openRegexSandboxDialog(List<Map<String, dynamic>> regexScripts) {
    const sampleText =
        '<thinking>内部推理：角色此刻略带羞涩但假装镇定。</thinking>\n'
        '*她轻拢长发，眼尾弯起一抹狡黠的弧度。*\n\n'
        '「欢迎回到墨屿酒馆，{{user}}——今晚的剧情准备从哪一幕开始？」\n'
        '<status>地点: 星渊观测塔 | 好感度: 78 | 心境: 欣喜</status>';
    final inputCtrl = TextEditingController(text: sampleText);

    ({String output, List<String> hits, List<String> errors}) runScripts(
      String source,
    ) {
      var text = source;
      final hits = <String>[];
      final errors = <String>[];
      for (var i = 0; i < regexScripts.length; i++) {
        final script = regexScripts[i];
        if (script['disabled'] == true) continue;
        final name = (script['scriptName'] ?? '规则 #${i + 1}').toString().trim();
        final rawPat = (script['findRegex'] ?? '').toString();
        final replaceWith = (script['replaceString'] ?? '').toString();
        if (rawPat.isEmpty) continue;

        String pattern = rawPat;
        bool caseSensitive = true;
        bool multiLine = false;
        bool dotAll = false;
        if (rawPat.startsWith('/') && rawPat.lastIndexOf('/') > 0) {
          final lastSlash = rawPat.lastIndexOf('/');
          pattern = rawPat.substring(1, lastSlash);
          final flags = rawPat.substring(lastSlash + 1);
          caseSensitive = !flags.contains('i');
          multiLine = flags.contains('m');
          dotAll = flags.contains('s');
        }
        try {
          final rx = RegExp(
            pattern,
            caseSensitive: caseSensitive,
            multiLine: multiLine,
            dotAll: dotAll,
          );
          final next = text.replaceAllMapped(rx, (m) {
            var rep = replaceWith.replaceAll('{{match}}', m.group(0) ?? '');
            for (var g = 1; g <= m.groupCount; g++) {
              rep = rep.replaceAll('\$$g', m.group(g) ?? '');
            }
            return rep;
          });
          if (next != text) {
            hits.add(name.isEmpty ? '规则 #${i + 1}' : name);
            text = next;
          }
        } catch (e) {
          errors.add('$name: 正则语法无效 ($e)');
        }
      }
      return (output: text, hits: hits, errors: errors);
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final tokens = ctx.tavernTokens;
          final res = runScripts(inputCtrl.text);
          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                Icon(Icons.science_rounded, color: tokens.accent, size: 22),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '正则实时调试沙盒',
                    style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    inputCtrl.text = sampleText;
                    setDialogState(() {});
                  },
                  child: const Text('填入示例'),
                ),
              ],
            ),
            content: SizedBox(
              width: 680,
              height: 430,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      Chip(
                        label: Text(
                          '已启用 ${regexScripts.where((r) => r['disabled'] != true).length} / ${regexScripts.length} 条规则',
                          style: const TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                      if (res.hits.isEmpty)
                        Chip(
                          label: const Text('当前示例未命中任何替换',
                              style: TextStyle(fontSize: 12)),
                          visualDensity: VisualDensity.compact,
                        )
                      else
                        for (final h in res.hits)
                          Chip(
                            label: Text('✓ 命中：$h',
                                style: const TextStyle(fontSize: 12)),
                            backgroundColor:
                                tokens.accent.withOpacityCompat(0.16),
                            visualDensity: VisualDensity.compact,
                          ),
                    ],
                  ),
                  if (res.errors.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      res.errors.join(' | '),
                      style: const TextStyle(
                          fontSize: 12, color: Colors.redAccent),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '模拟 AI 原始回复（可任意编辑）',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Expanded(
                                child: TextField(
                                  key: const Key('regex_sandbox_input'),
                                  controller: inputCtrl,
                                  maxLines: null,
                                  expands: true,
                                  textAlignVertical: TextAlignVertical.top,
                                  onChanged: (_) => setDialogState(() {}),
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.55,
                                    color: tokens.primaryText,
                                  ),
                                  decoration: const InputDecoration(
                                    border: OutlineInputBorder(),
                                    contentPadding: EdgeInsets.all(10),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '正则清洗后的最终显示正文',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.accent,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Expanded(
                                child: Container(
                                  key: const Key('regex_sandbox_output'),
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceElevated
                                        .withOpacityCompat(0.85),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color:
                                          tokens.accent.withOpacityCompat(0.32),
                                    ),
                                  ),
                                  child: SingleChildScrollView(
                                    child: SelectableText(
                                      res.output.isEmpty
                                          ? '（替换后正文为空，请检查正则是否误删了全部内容！）'
                                          : res.output,
                                      style: TextStyle(
                                        fontSize: 13,
                                        height: 1.55,
                                        color: res.output.isEmpty
                                            ? Colors.orangeAccent
                                            : tokens.primaryText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('关闭沙盒'),
              ),
            ],
          );
        },
      ),
    ).whenComplete(inputCtrl.dispose);
  }
}

class _MaxTokensInputDialog extends StatefulWidget {
  const _MaxTokensInputDialog({required this.initialValue});

  final int initialValue;

  @override
  State<_MaxTokensInputDialog> createState() => _MaxTokensInputDialogState();
}

class _MaxTokensInputDialogState extends State<_MaxTokensInputDialog> {
  late final TextEditingController _ctrl;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: '${widget.initialValue}');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_ctrl.text.trim());
    if (parsed == null || parsed < 128 || parsed > 65536) {
      setState(() {
        _errorText = '请输入 128 ~ 65536 之间的有效整数';
      });
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
      ),
      title: const Text(
        '精确设置最大回复长度',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '可填写 128 ~ 65536 之间的任意整数（例如外部预设常用的 30000、32768、65536）。',
            style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('preset_max_tokens_dialog_input'),
            controller: _ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Max Tokens',
              hintText: '如 30000',
              errorText: _errorText,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('preset_max_tokens_dialog_confirm'),
          onPressed: _submit,
          child: const Text('确定'),
        ),
      ],
    );
  }
}
