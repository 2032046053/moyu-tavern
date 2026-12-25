import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';
import '../domain/portrait_media.dart';
import '../../worldbook/domain/worldbook_package.dart';
import 'widgets/portrait_import_sheet.dart';

/// 自定义创建酒馆 / 角色工坊界面
/// - 顶部实时渲染带高清背景立绘的海报卡预览
/// - 内置立绘缩略图一键选用 + 自定义网络立绘直链
/// - 支持从左侧抽屉「导入角色卡」直接呼出 JSON 解析器
class CreateTavernScreen extends ConsumerStatefulWidget {
  const CreateTavernScreen({
    super.key,
    this.autoOpenJsonImport = false,
    this.editingCharacterId,
  });

  final bool autoOpenJsonImport;
  final String? editingCharacterId;

  @override
  ConsumerState<CreateTavernScreen> createState() => _CreateTavernScreenState();
}

class _CreateTavernScreenState extends ConsumerState<CreateTavernScreen> {
  final _nameCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _taglineCtrl = TextEditingController();
  final _locationCtrl = TextEditingController(text: '专属酒馆 · 吧台前');
  final _portraitUrlCtrl = TextEditingController();
  final _personaCtrl = TextEditingController();
  final _openingCtrl = TextEditingController();
  final List<TextEditingController> _altGreetingCtrls = <TextEditingController>[];
  final _customTagCtrl = TextEditingController();
  final _voiceActingStyleCtrl = TextEditingController();

  String _selectedBuiltInPortrait = TavernPortraitImage.crimsonPortrait;
  String _selectedVoicePresetId = 'sakura_genki';
  PortraitMediaType _portraitType = PortraitMediaType.image;
  PortraitMediaMeta _portraitMeta = PortraitMediaMeta.empty;
  final TavernLive2dController _live2dPreviewCtrl = TavernLive2dController();
  TavernColorPalette _selectedPalette = TavernColorPalette.presets.first;
  final Set<String> _selectedTags = {'奇幻', '长文RP'};
  bool _enableStatusBar = true;
  double _initialAffinity = 65;
  bool _saving = false;
  bool _uploadingPortrait = false;
  bool _syncingUrlProgrammatically = false;
  List<WorldbookEntryModel> _pendingEmbeddedLorebook = const [];
  String _pendingEmbeddedLorebookTitle = '';
  String _pendingEmbeddedLorebookSummary = '';
  String _pendingRawCardJson = '';

  static const List<String> _presetTags = [
    '奇幻',
    '赛博',
    '日常',
    '古风',
    '悬疑',
    '治愈',
    '慢热',
    '长文RP',
  ];

  bool get _isEditing =>
      widget.editingCharacterId != null &&
      widget.editingCharacterId!.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    for (final ctrl in [
      _nameCtrl,
      _titleCtrl,
      _taglineCtrl,
    ]) {
      ctrl.addListener(_onPreviewFieldChanged);
    }
    _portraitUrlCtrl.addListener(_onPortraitUrlEdited);

    if (_isEditing) {
      final existing = ref
          .read(characterListProvider.notifier)
          .getById(widget.editingCharacterId!);
      if (existing != null) {
        _nameCtrl.text = existing.name;
        _titleCtrl.text = existing.title;
        _taglineCtrl.text = existing.tagline;
        _locationCtrl.text = existing.initialLocation;
        _personaCtrl.text = existing.systemPersona;
        _openingCtrl.text = existing.openingMessage;
        for (final g in existing.alternateGreetings) {
          _altGreetingCtrls.add(TextEditingController(text: g));
        }
        _enableStatusBar = existing.enableStatusBar;
        _initialAffinity = existing.initialAffinity.toDouble().clamp(0, 100);
        _selectedTags
          ..clear()
          ..addAll(existing.tags);
        _portraitType = existing.effectivePortraitType;
        _portraitMeta = existing.portraitMeta;
        final effVoice = existing.effectiveVoiceConfig;
        _selectedVoicePresetId = effVoice.voicePresetId;
        _voiceActingStyleCtrl.text = effVoice.actingStyle;
        final portrait = (existing.portraitAssetOrUrl ?? '').trim();
        final mediaCandidate = existing.portraitMeta.modelJsonUrl.isNotEmpty
            ? existing.portraitMeta.modelJsonUrl
            : portrait;
        if (mediaCandidate.startsWith('http://') ||
            mediaCandidate.startsWith('https://') ||
            mediaCandidate.startsWith('/uploads/') ||
            mediaCandidate.startsWith('data:')) {
          _syncingUrlProgrammatically = true;
          _portraitUrlCtrl.text =
              mediaCandidate.startsWith('data:') ? '' : mediaCandidate;
          _syncingUrlProgrammatically = false;
        } else if (portrait.isNotEmpty) {
          _selectedBuiltInPortrait = portrait;
        }
        for (final p in TavernColorPalette.presets) {
          if (p.accentColor.toARGB32() == existing.accentColor.toARGB32()) {
            _selectedPalette = p;
            break;
          }
        }
      }
    } else if (widget.autoOpenJsonImport) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showJsonImportDialog();
      });
    }
  }

  void _onPreviewFieldChanged() {
    if (mounted) setState(() {});
  }

  void _onPortraitUrlEdited() {
    if (_syncingUrlProgrammatically) return;
    final raw = _portraitUrlCtrl.text.trim();
    if (raw.isEmpty) {
      if (_portraitType != PortraitMediaType.image || !_portraitMeta.isEmpty) {
        setState(() {
          _portraitType = PortraitMediaType.image;
          _portraitMeta = PortraitMediaMeta.empty;
        });
      } else if (mounted) {
        setState(() {});
      }
      return;
    }
    final inferred = PortraitMediaTypeExt.inferFromUrl(raw);
    final fmt = PortraitMediaTypeExt.inferFormatFromUrl(raw);
    if (mounted) {
      setState(() {
        _portraitType = inferred;
        _portraitMeta = PortraitMediaMeta(
          mediaUrl: raw,
          modelJsonUrl: inferred == PortraitMediaType.live2d ? raw : '',
          format: fmt,
          loop: inferred != PortraitMediaType.image,
          muted: true,
          interactive: true,
        );
      });
    }
  }

  @override
  void dispose() {
    _voiceActingStyleCtrl.dispose();
    _live2dPreviewCtrl.dispose();
    for (final ctrl in [
      _nameCtrl,
      _titleCtrl,
      _taglineCtrl,
      _locationCtrl,
      _portraitUrlCtrl,
      _personaCtrl,
      _openingCtrl,
      _customTagCtrl,
    ]) {
      ctrl.dispose();
    }
    for (final ctrl in _altGreetingCtrls) {
      ctrl.dispose();
    }
    _altGreetingCtrls.clear();
    super.dispose();
  }

  String get _effectivePortraitSource {
    if (_portraitType == PortraitMediaType.live2d) {
      if (_portraitMeta.posterUrl.isNotEmpty) return _portraitMeta.posterUrl;
      if (_portraitMeta.modelJsonUrl.isNotEmpty) {
        return _portraitMeta.modelJsonUrl;
      }
    }
    if (_portraitMeta.mediaUrl.isNotEmpty) {
      return _portraitMeta.mediaUrl;
    }
    final customUrl = _portraitUrlCtrl.text.trim();
    return customUrl.isNotEmpty ? customUrl : _selectedBuiltInPortrait;
  }

  void _applyPortraitImportResult(PortraitImportResult res) {
    final displayUrl = res.portraitType == PortraitMediaType.live2d
        ? (res.portraitMeta.modelJsonUrl.isNotEmpty
            ? res.portraitMeta.modelJsonUrl
            : res.portraitUrl)
        : res.portraitUrl;
    setState(() {
      _portraitType = res.portraitType;
      _portraitMeta = res.portraitMeta;
      _syncingUrlProgrammatically = true;
      _portraitUrlCtrl.text = displayUrl.startsWith('data:') ? '' : displayUrl;
      _syncingUrlProgrammatically = false;
    });
  }

  Future<void> _pickDynamicPortraitFromLocal() async {
    if (_uploadingPortrait) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'webp',
          'gif',
          'mp4',
          'webm',
          'png',
          'jpg',
          'jpeg',
        ],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _uploadingPortrait = true);
      final rawRes = await TavernApiClient.instance.uploadPortraitMediaBytes(
        bytes,
        filename: file.name.isEmpty ? 'portrait.webp' : file.name,
      );
      final parsed = PortraitImportResult.fromApiJson(rawRes);
      if (!mounted) return;
      _applyPortraitImportResult(parsed);
      final label = parsed.portraitType.labelFor(format: parsed.portraitMeta.format);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已导入并应用$label'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('立绘导入失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _uploadingPortrait = false);
    }
  }

  Future<void> _openPortraitImportSheet(PortraitImportTab initialTab) async {
    final res = await showPortraitImportSheet(
      context,
      initialUrl: _effectivePortraitSource,
      initialType: _portraitType,
      initialMeta: _portraitMeta,
      initialTab: initialTab,
      title: initialTab == PortraitImportTab.live2d
          ? '导入真 Live2D（.moc3 / .zip）模型'
          : '导入动态立绘（WebP / GIF / MP4）',
    );
    if (res == null || !mounted) return;
    _applyPortraitImportResult(res);
    final label = res.portraitType.labelFor(format: res.portraitMeta.format);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已应用$label立绘')),
    );
  }

  void _insertInto(
    TextEditingController controller,
    String prefix, [
    String suffix = '',
  ]) {
    final val = controller.value;
    final text = val.text;
    final start = val.selection.isValid ? val.selection.start : text.length;
    final end = val.selection.isValid ? val.selection.end : text.length;
    final selected = text.substring(start, end);

    final nextText =
        '${text.substring(0, start)}$prefix$selected$suffix${text.substring(end)}';
    final nextOffset = start + prefix.length + selected.length;

    controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
  }

  void _showJsonImportDialog() {
    final jsonCtrl = TextEditingController();
    bool uploadingCard = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final tokens = ctx.tavernTokens;
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(24)),
                ),
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '导入角色卡（支持 PNG 原图 / JSON / CHARX）',
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '直接选取 SillyTavern / TavernAI 的 PNG、JSON 或 CHARX 角色卡，自动提取角色人设、开场白、配套世界书（同步加入我的世界书并自动绑定该角色）并将原图设为立绘。\n提示：微信/QQ 转发保存时请勾选「原图」，避免被压缩为 JPG 导致元数据丢失。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: uploadingCard
                                ? null
                                : () async {
                                    try {
                                      final picked =
                                          await FilePicker.platform.pickFiles(
                                        type: FileType.custom,
                                        allowedExtensions: ['png', 'json', 'charx'],
                                        withData: true,
                                      );
                                      if (!ctx.mounted || !mounted) return;
                                      if (picked == null ||
                                          picked.files.isEmpty) {
                                        return;
                                      }
                                      final f = picked.files.first;
                                      final bytes = f.bytes;
                                      if (bytes == null || bytes.isEmpty) {
                                        return;
                                      }
                                      setSheetState(() => uploadingCard = true);
                                      final imported = await ref
                                          .read(characterListProvider.notifier)
                                          .importCharacterCardFileWithResult(
                                            bytes,
                                            filename: f.name.isEmpty
                                                ? 'card.png'
                                                : f.name,
                                          );
                                      if (!ctx.mounted || !sheetCtx.mounted || !mounted) return;
                                      Navigator.pop(sheetCtx);
                                      if (!mounted) return;
                                      final created = imported.character;
                                      final wbMsg = imported.hasCompanionWorldbook
                                          ? '并同步导入配套世界书《${imported.worldbookTitle}》（${imported.worldbookEntries} 条设定，已自动绑定）'
                                          : '已同步至酒馆书架';
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            '已成功导入角色卡「${created.name}」，$wbMsg',
                                          ),
                                        ),
                                      );
                                      context.go('/chat/${created.id}');
                                    } catch (e) {
                                      if (!ctx.mounted || !mounted) return;
                                      setSheetState(
                                          () => uploadingCard = false);
                                      if (mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(content: Text('导入失败：$e')),
                                        );
                                      }
                                    }
                                  },
                            icon: uploadingCard
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.image_search_rounded,
                                    size: 18),
                            label: Text(
                              uploadingCard
                                  ? '正在解析角色卡与配套世界书...'
                                  : '选择 PNG / JSON / CHARX 角色卡一键导入',
                            ),
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 14),
                          child: Row(
                            children: [
                              Expanded(child: Divider()),
                              Padding(
                                padding: EdgeInsets.symmetric(horizontal: 10),
                                child: Text(
                                  '或手动粘贴 JSON 文本',
                                  style: TextStyle(fontSize: 12.6),
                                ),
                              ),
                              Expanded(child: Divider()),
                            ],
                          ),
                        ),
                        TextField(
                          controller: jsonCtrl,
                          minLines: 4,
                          maxLines: 8,
                          decoration: const InputDecoration(
                            hintText: '粘贴标准 Tavern / Character Card V2 JSON 内容…',
                            border: OutlineInputBorder(),
                          ),
                          style: const TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.pop(sheetCtx),
                              child: const Text('取消'),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              onPressed: () {
                                final parsed = CharacterListNotifier
                                    .tryParseCharacterCardJson(jsonCtrl.text);
                                if (parsed == null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('未能识别有效的角色卡 JSON 格式'),
                                    ),
                                  );
                                  return;
                                }
                                setState(() {
                                  _nameCtrl.text = parsed.name;
                                  _titleCtrl.text = parsed.title;
                                  if (parsed.persona.isNotEmpty) {
                                    _personaCtrl.text = parsed.persona;
                                  }
                                  if (parsed.firstMes.isNotEmpty) {
                                    _openingCtrl.text = parsed.firstMes;
                                  }
                                  if (parsed.alternateGreetings.isNotEmpty) {
                                    for (final c in _altGreetingCtrls) {
                                      c.dispose();
                                    }
                                    _altGreetingCtrls
                                      ..clear()
                                      ..addAll(
                                        parsed.alternateGreetings.map(
                                          (g) => TextEditingController(text: g),
                                        ),
                                      );
                                  }
                                  if (parsed.tags.isNotEmpty) {
                                    _selectedTags
                                      ..clear()
                                      ..addAll(parsed.tags);
                                  }
                                  _pendingEmbeddedLorebook =
                                      parsed.embeddedLorebook;
                                  _pendingEmbeddedLorebookTitle =
                                      parsed.embeddedLorebookTitle;
                                  _pendingEmbeddedLorebookSummary =
                                      parsed.embeddedLorebookSummary;
                                  _pendingRawCardJson = parsed.rawJson;
                                });
                                Navigator.pop(sheetCtx);
                                final loreTip = parsed.embeddedLorebook.isNotEmpty
                                    ? '（含配套世界书《${parsed.embeddedLorebookTitle}》共 ${parsed.embeddedLorebook.length} 条，创建时自动导入并绑定）'
                                    : '，可继续微调立绘与氛围';
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '已解析角色「${parsed.name}」$loreTip',
                                    ),
                                  ),
                                );
                              },
                              child: const Text('解析 JSON 填入表单'),
                            ),
                          ],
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

  Future<void> _handleCreate() async {
    if (_saving) return;
    final name = _nameCtrl.text.trim();
    final title = _titleCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先填写酒馆主理人 / 角色名称')),
      );
      return;
    }

    final resolvedTitle = title.isEmpty ? '深夜秘境 · 专属酒馆主理人' : title;
    final resolvedOpening = _openingCtrl.text.trim().isEmpty
        ? '*木门上的风铃轻响，灯火映出温暖的轮廓。$name抬起头看向刚进门的你，微微一笑。*\n\n'
            '「欢迎来到我的酒馆，{{user}}。今晚想喝点什么，还是直接聊聊你的故事？」'
        : _openingCtrl.text.trim();

    final resolvedTagline = _taglineCtrl.text.trim().isEmpty
        ? resolvedOpening.replaceAll('\n', ' ')
        : _taglineCtrl.text.trim();

    final targetId = _isEditing
        ? widget.editingCharacterId!
        : 'custom_${DateTime.now().millisecondsSinceEpoch}';

    final newCard = CharacterCardModel(
      id: targetId,
      name: name,
      title: resolvedTitle,
      tagline: resolvedTagline,
      tags: _selectedTags.isEmpty ? const ['自建'] : _selectedTags.toList(),
      openingMessage: resolvedOpening,
      alternateGreetings: _altGreetingCtrls
          .map((c) => c.text.trim())
          .where((s) => s.isNotEmpty)
          .toList(),
      themeColors: _selectedPalette.gradientColors,
      accentColor: _selectedPalette.accentColor,
      lorebookCount: _enableStatusBar ? 2 : 1,
      lastMessagePreview: resolvedTagline,
      lastActiveLabel: _isEditing ? '已编辑' : '刚刚创建',
      systemPersona: _personaCtrl.text.trim(),
      initialLocation: _locationCtrl.text.trim().isEmpty
          ? '专属酒馆 · 吧台前'
          : _locationCtrl.text.trim(),
      initialAffinity: _initialAffinity.round(),
      enableStatusBar: _enableStatusBar,
      isCustom: true,
      portraitAssetOrUrl: _effectivePortraitSource,
      portraitType: _portraitType,
      portraitMeta: _portraitMeta,
      voiceConfig: CharacterVoiceConfig(
        voicePresetId: _selectedVoicePresetId,
        actingStyle: _voiceActingStyleCtrl.text.trim(),
      ),
    );

    setState(() => _saving = true);
    try {
      final repository = ref.read(characterListProvider.notifier);
      final saved = _isEditing
          ? await repository.updateCustomTavern(newCard)
          : await repository.addCustomTavern(
              newCard,
              embeddedLorebook: _pendingEmbeddedLorebook.isNotEmpty
                  ? _pendingEmbeddedLorebook
                  : null,
              embeddedLorebookTitle: _pendingEmbeddedLorebookTitle,
              embeddedLorebookSummary: _pendingEmbeddedLorebookSummary,
              rawCardJson: _pendingRawCardJson,
            );
      if (!mounted) return;
      if (_isEditing) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已保存角色书「$name」的修改')),
        );
        context.pop();
      } else {
        if (_pendingEmbeddedLorebook.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '已创建「$name」并同步导入配套世界书《$_pendingEmbeddedLorebookTitle》（${_pendingEmbeddedLorebook.length} 条设定）',
              ),
            ),
          );
        }
        context.pushReplacement('/chat/${saved.id}');
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('角色保存失败，已保留表单内容：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  List<Widget> _buildFormSections(
    TavernThemeTokens tokens,
    UiPreferences prefs, {
    required bool isDesktop,
  }) {
    return [
      if (!_isEditing && _pendingEmbeddedLorebook.isNotEmpty)
        Container(
          key: const Key('pending_companion_worldbook_banner'),
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: _selectedPalette.accentColor.withOpacityCompat(0.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _selectedPalette.accentColor.withOpacityCompat(0.36),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.auto_stories_rounded,
                size: 19,
                color: _selectedPalette.accentColor,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '已携带配套世界书《$_pendingEmbeddedLorebookTitle》（共 ${_pendingEmbeddedLorebook.length} 条设定），创建后将自动加入「我的世界书」并绑定至该角色',
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              IconButton(
                tooltip: '取消携带配套世界书',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: tokens.secondaryText,
                ),
                onPressed: () {
                  setState(() {
                    _pendingEmbeddedLorebook = const [];
                    _pendingEmbeddedLorebookTitle = '';
                    _pendingEmbeddedLorebookSummary = '';
                    _pendingRawCardJson = '';
                  });
                },
              ),
            ],
          ),
        ),
      // 1. 立绘底图与氛围色盘选择
      _FormSectionCard(
        title: '一、 角色背景立绘与色盘',
        blur: prefs.glassBlur,
        children: [
          Text(
            '选择内置立绘，或下方直接导入循环 WebP / GIF / MP4 动态立绘与真 Live2D（.moc3）模型',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: tokens.secondaryText,
            ),
          ),
          const SizedBox(height: 10),
          TavernHorizontalGallery(
            height: 98,
            separatorWidth: 10,
            itemCount: TavernPortraitImage.builtInPortraits.length,
            itemBuilder: (context, index) {
              final item = TavernPortraitImage.builtInPortraits[index];
              final itemType =
                  PortraitMediaTypeExt.inferFromUrl(item.assetPath);
              final isSelected = _portraitUrlCtrl.text.trim().isEmpty &&
                  _selectedBuiltInPortrait == item.assetPath &&
                  (_portraitMeta.isEmpty ||
                      _portraitMeta.mediaUrl == item.assetPath);
              return GestureDetector(
                onTap: () {
                  setState(() {
                    _syncingUrlProgrammatically = true;
                    _portraitUrlCtrl.clear();
                    _syncingUrlProgrammatically = false;
                    _portraitType = itemType;
                    _portraitMeta = TavernPortraitImage.buildBuiltInMeta(
                      item.assetPath,
                    );
                    _selectedBuiltInPortrait =
                        inferPairedPortraitMediaUrl(item.assetPath) ??
                            item.assetPath;
                  });
                },
                child: Container(
                  width: 78,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isSelected
                          ? _selectedPalette.accentColor
                          : tokens.glassBorder,
                      width: isSelected ? 2 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      TavernPortraitImage(
                        source: item.assetPath,
                        enableVideo: false,
                        enableAnimation: false,
                        maxDecodeWidth: 320,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.35),
                      ),
                      if (itemType.isDynamic)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  tokens.accent,
                                  tokens.secondaryAccent,
                                ],
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              itemType == PortraitMediaType.video
                                  ? 'MP4'
                                  : '动态',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 3,
                            vertical: 3,
                          ),
                          color: Colors.black.withOpacityCompat(0.62),
                          child: Text(
                            item.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 11.6,
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          if (isDesktop)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('import_dynamic_portrait_button'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _selectedPalette.accentColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      side: BorderSide(
                        color: _selectedPalette.accentColor
                            .withOpacityCompat(0.5),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _uploadingPortrait
                        ? null
                        : _pickDynamicPortraitFromLocal,
                    icon: _uploadingPortrait
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.add_photo_alternate_outlined,
                            size: 17,
                          ),
                    label: Text(
                      _uploadingPortrait
                          ? '正在上传立绘媒体…'
                          : '导入本地动态立绘 / 图片',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: const Key('import_live2d_portrait_button'),
                    style: FilledButton.styleFrom(
                      foregroundColor: _selectedPalette.accentColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _uploadingPortrait
                        ? null
                        : () => _openPortraitImportSheet(
                              PortraitImportTab.live2d,
                            ),
                    icon: const Icon(
                      Icons.auto_awesome_motion_rounded,
                      size: 17,
                    ),
                    label: Text(
                      _portraitType == PortraitMediaType.live2d
                          ? '调校 Live2D 模型'
                          : '导入真 Live2D (.moc3)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            )
          else ...[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('import_dynamic_portrait_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _selectedPalette.accentColor,
                  side: BorderSide(
                    color: _selectedPalette.accentColor.withOpacityCompat(0.5),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _uploadingPortrait
                    ? null
                    : _pickDynamicPortraitFromLocal,
                icon: _uploadingPortrait
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(
                        Icons.add_photo_alternate_outlined,
                        size: 18,
                      ),
                label: Text(
                  _uploadingPortrait
                      ? '正在上传立绘媒体…'
                      : '导入本地立绘（WebP / GIF / MP4 / 图片）',
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                key: const Key('import_live2d_portrait_button'),
                style: FilledButton.styleFrom(
                  foregroundColor: _selectedPalette.accentColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _uploadingPortrait
                    ? null
                    : () => _openPortraitImportSheet(PortraitImportTab.live2d),
                icon: const Icon(
                  Icons.auto_awesome_motion_rounded,
                  size: 18,
                ),
                label: Text(
                  _portraitType == PortraitMediaType.live2d
                      ? '已接入 Live2D 模型 · 点击调校或更换（.zip / .moc3）'
                      : '导入真 Live2D 模型（.zip / .moc3 / .model3.json）',
                ),
              ),
            ),
          ],
          if (_portraitType.isDynamic) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: _selectedPalette.accentColor.withOpacityCompat(0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _selectedPalette.accentColor.withOpacityCompat(0.32),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _portraitType == PortraitMediaType.live2d
                            ? Icons.animation_rounded
                            : Icons.movie_filter_rounded,
                        size: 16,
                        color: _selectedPalette.accentColor,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '当前已启用：${_portraitType.labelFor(format: _portraitMeta.format)}'
                          '${_portraitMeta.moc3VersionLabel.isNotEmpty ? " · ${_portraitMeta.moc3VersionLabel}" : ""}',
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: () => _openPortraitImportSheet(
                          _portraitType == PortraitMediaType.live2d
                              ? PortraitImportTab.live2d
                              : PortraitImportTab.media,
                        ),
                        child: const Text('调校 / 封面'),
                      ),
                    ],
                  ),
                  if (_portraitType == PortraitMediaType.live2d &&
                      (_portraitMeta.motions.isNotEmpty ||
                          _portraitMeta.expressions.isNotEmpty)) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in _portraitMeta.motions.take(4))
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '动作 $m',
                              style: const TextStyle(fontSize: 12.2),
                            ),
                            onPressed: () =>
                                _live2dPreviewCtrl.triggerMotion(m),
                          ),
                        for (final e in _portraitMeta.expressions.take(4))
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '表情 $e',
                              style: const TextStyle(fontSize: 12.2),
                            ),
                            onPressed: () =>
                                _live2dPreviewCtrl.setExpression(e),
                          ),
                      ],
                    ),
                  ],
                  for (final warn in _portraitMeta.warnings)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '提示：$warn',
                        style: const TextStyle(
                          fontSize: 12.2,
                          color: Colors.orangeAccent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          _LabeledInput(
            label:
                '自定义立绘直链（支持 WebP / GIF / MP4 / .model3.json / 图片）',
            hint: 'https://... 或上传后自动回填',
            controller: _portraitUrlCtrl,
          ),
          const SizedBox(height: 14),
          Text(
            '边框与气泡强调色盘',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: tokens.secondaryText,
            ),
          ),
          const SizedBox(height: 9),
          Wrap(
            spacing: 9,
            runSpacing: 9,
            children: TavernColorPalette.presets.map((palette) {
              final isSelected = palette.id == _selectedPalette.id;
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: TavernPressScale(
                  pressedScale: 0.95,
                  child: GestureDetector(
                    onTap: () => setState(() => _selectedPalette = palette),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: palette.gradientColors,
                        ),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: isSelected
                              ? palette.accentColor
                              : Colors.white.withOpacityCompat(0.16),
                          width: isSelected ? 1.6 : 0.9,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: palette.accentColor,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            palette.name,
                            style: const TextStyle(
                              fontSize: 12.6,
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),

      const SizedBox(height: 16),

      // 2. 基础名片信息组
      _FormSectionCard(
        title: '二、 酒馆与主理人名片',
        blur: prefs.glassBlur,
        children: [
          if (isDesktop) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _LabeledInput(
                    fieldKey: const Key('create_tavern_name_field'),
                    label: '角色 / 酒馆主理人姓名 *',
                    hint: '例如：艾莉娅、白川 零',
                    controller: _nameCtrl,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: _LabeledInput(
                    label: '酒馆场景与头衔',
                    hint: '例如：迷雾港湾 · 占卜酒馆老板娘',
                    controller: _titleCtrl,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 6,
                  child: _LabeledInput(
                    label: '首页卡片氛围引言',
                    hint: '展示在书架海报底部的一句话台词…',
                    controller: _taglineCtrl,
                    maxLines: 2,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  flex: 4,
                  child: _LabeledInput(
                    label: '初始所在场景地点',
                    hint: '例如：二楼露台 · 壁炉旁',
                    controller: _locationCtrl,
                  ),
                ),
              ],
            ),
          ] else ...[
            _LabeledInput(
              fieldKey: const Key('create_tavern_name_field'),
              label: '角色 / 酒馆主理人姓名 *',
              hint: '例如：艾莉娅、白川 零',
              controller: _nameCtrl,
            ),
            const SizedBox(height: 12),
            _LabeledInput(
              label: '酒馆场景与头衔',
              hint: '例如：迷雾港湾 · 占卜酒馆老板娘',
              controller: _titleCtrl,
            ),
            const SizedBox(height: 12),
            _LabeledInput(
              label: '首页卡片氛围引言',
              hint: '展示在书架海报底部的一句话台词…',
              controller: _taglineCtrl,
              maxLines: 2,
            ),
            const SizedBox(height: 12),
            _LabeledInput(
              label: '初始所在场景地点',
              hint: '例如：二楼露台 · 壁炉旁',
              controller: _locationCtrl,
            ),
          ],
          const SizedBox(height: 14),
          Text(
            '题材与风格标签',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: tokens.secondaryText,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              ...{..._presetTags, ..._selectedTags}.map((tag) {
                final selected = _selectedTags.contains(tag);
                return FilterChip(
                  label: Text(tag),
                  selected: selected,
                  selectedColor:
                      _selectedPalette.accentColor.withOpacityCompat(0.28),
                  checkmarkColor: tokens.primaryText,
                  labelStyle: TextStyle(
                    fontSize: 12,
                    color: selected ? tokens.primaryText : tokens.secondaryText,
                  ),
                  onSelected: (val) {
                    setState(() {
                      if (val) {
                        _selectedTags.add(tag);
                      } else {
                        _selectedTags.remove(tag);
                      }
                    });
                  },
                );
              }),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customTagCtrl,
                  style: TextStyle(fontSize: 13, color: tokens.primaryText),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '输入自定义标签…',
                    hintStyle: TextStyle(
                      fontSize: 12.5,
                      color: tokens.secondaryText,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: tokens.glassBorder),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () {
                  final t = _customTagCtrl.text.trim();
                  if (t.isNotEmpty) {
                    setState(() {
                      _selectedTags.add(t);
                      _customTagCtrl.clear();
                    });
                  }
                },
                child: const Text('添加'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  '专属配音声线与演戏风格（对话可富有感情念出台词）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: _selectedPalette.accentColor,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () async {
                  final err = await ref
                      .read(characterVoiceProvider.notifier)
                      .auditionVoice(
                        voiceConfig: CharacterVoiceConfig(
                          voicePresetId: _selectedVoicePresetId,
                          actingStyle: _voiceActingStyleCtrl.text.trim(),
                        ),
                      );
                  if (err != null && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(err)),
                    );
                  }
                },
                icon: const Icon(Icons.volume_up_rounded, size: 15),
                label: const Text('试听', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: VoicePresetOption.defaults.map((opt) {
              final selected = _selectedVoicePresetId == opt.id;
              return ChoiceChip(
                label: Text('${opt.label} · ${opt.badge}'),
                selected: selected,
                selectedColor:
                    _selectedPalette.accentColor.withOpacityCompat(0.28),
                labelStyle: TextStyle(
                  fontSize: 12.6,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? tokens.primaryText : tokens.secondaryText,
                ),
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    setState(() => _selectedVoicePresetId = opt.id),
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
          _LabeledInput(
            label: '角色表演气质补充（选填，例如：慵懒轻笑、低声耳语、娇嗔撒娇）',
            hint: '留空将根据角色每句台词上下文动作自动导演情绪…',
            controller: _voiceActingStyleCtrl,
          ),
        ],
      ),

      const SizedBox(height: 16),

      // 3. 灵魂设定与开场白
      _FormSectionCard(
        title: '三、 角色灵魂设定与开场白',
        blur: prefs.glassBlur,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '角色性格与酒馆背景设定',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
              _MiniInsertButton(
                label: '+ {{char}}',
                onTap: () => _insertInto(_personaCtrl, '{{char}}'),
              ),
              const SizedBox(width: 6),
              _MiniInsertButton(
                label: '+ {{user}}',
                onTap: () => _insertInto(_personaCtrl, '{{user}}'),
              ),
            ],
          ),
          const SizedBox(height: 7),
          _RawMultilineField(
            controller: _personaCtrl,
            hint: '描述 {{char}} 的身世、说话语气、与 {{user}} 的关系，以及这家酒馆的独特规则…',
            minLines: 3,
            maxLines: 6,
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  '推门首句开场白',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.secondaryText,
                  ),
                ),
              ),
              _MiniInsertButton(
                label: '*动作*',
                onTap: () => _insertInto(_openingCtrl, '*', '*'),
              ),
              const SizedBox(width: 6),
              _MiniInsertButton(
                label: '「对话」',
                onTap: () => _insertInto(_openingCtrl, '「', '」'),
              ),
              const SizedBox(width: 6),
              _MiniInsertButton(
                label: '{{user}}',
                onTap: () => _insertInto(_openingCtrl, '{{user}}'),
              ),
            ],
          ),
          const SizedBox(height: 7),
          _RawMultilineField(
            controller: _openingCtrl,
            hint: '*风铃轻响，她抬眸望向你…*\n「欢迎光临，{{user}}。」（留空将自动生成默认开场白）',
            minLines: 4,
            maxLines: 8,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '平行世界备用开场白（${_altGreetingCtrls.length} 条）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _altGreetingCtrls.length >= 12
                    ? null
                    : () => setState(
                          () => _altGreetingCtrls.add(TextEditingController()),
                        ),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('新增开场白', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
          if (_altGreetingCtrls.isEmpty)
            Text(
              '可添加多个平行时间线或不同场景的开局剧本，进聊天室后在首楼直接左右切换 ◀ 1/N ▶（兼容 SillyTavern alternate_greetings）',
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            )
          else
            for (var i = 0; i < _altGreetingCtrls.length; i++) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    '备用开场白 #${i + 2}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '移除此开场白',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.delete_outline_rounded, size: 17),
                    onPressed: () {
                      setState(() {
                        final removed = _altGreetingCtrls.removeAt(i);
                        removed.dispose();
                      });
                    },
                  ),
                ],
              ),
              _RawMultilineField(
                controller: _altGreetingCtrls[i],
                hint: '输入另一条世界线的开局剧情（支持 {{user}} 与 {{char}} 宏）…',
                minLines: 2,
                maxLines: 5,
              ),
            ],
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            dense: true,
            activeThumbColor: _selectedPalette.accentColor,
            title: Text(
              '开启原生好感度 / 场景状态栏卡片',
              style: TextStyle(
                fontSize: 13.5,
                color: tokens.primaryText,
              ),
            ),
            subtitle: Text(
              '在每轮回复底部展示时间、地点、心境与好感度进度条',
              style: TextStyle(
                fontSize: 12.6,
                color: tokens.secondaryText,
              ),
            ),
            value: _enableStatusBar,
            onChanged: (v) => setState(() => _enableStatusBar = v),
          ),
          if (_enableStatusBar) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '初始好感度',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: tokens.secondaryText,
                  ),
                ),
                Text(
                  '${_initialAffinity.round()} / 100',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _selectedPalette.accentColor,
                  ),
                ),
              ],
            ),
            Slider(
              value: _initialAffinity,
              min: 0,
              max: 100,
              activeColor: _selectedPalette.accentColor,
              onChanged: (v) => setState(() => _initialAffinity = v),
            ),
          ],
        ],
      ),
    ];
  }

  Widget _buildSubmitCta() {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: _selectedPalette.accentColor,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        onPressed: _saving ? null : _handleCreate,
        icon: const Icon(Icons.auto_awesome_rounded, size: 19),
        label: Text(
          _isEditing ? '保存角色书修改' : '点亮招牌并进入酒馆',
          style: const TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final isDesktop = isDesktopTavernLayout(context);

    final previewName =
        _nameCtrl.text.trim().isEmpty ? '未命名角色' : _nameCtrl.text.trim();
    final previewTitle = _titleCtrl.text.trim().isEmpty
        ? '星夜秘境 · 专属酒馆主理人'
        : _titleCtrl.text.trim();
    final previewTagline = _taglineCtrl.text.trim().isEmpty
        ? '「在这里写下推开酒馆木门时的第一抹印象……」'
        : _taglineCtrl.text.trim();

    if (isDesktop) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1220,
          stageKey: const Key('desktop_create_tavern_stage'),
          title: _isEditing ? '二次编辑角色书' : '创建专属酒馆',
          subtitle: '定制动态立绘 / 真 Live2D (.moc3)、性格灵魂与推门开场白，左侧实时预览成卡效果',
          glyph: TavernVectorGlyph.workshop,
          actions: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: _selectedPalette.accentColor,
                side: BorderSide(
                  color: _selectedPalette.accentColor.withOpacityCompat(0.5),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: _showJsonImportDialog,
              icon: const Icon(Icons.file_upload_outlined, size: 16),
              label: const Text(
                '导入 JSON / PNG',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ],
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 左翼：沉浸竖版海报舞台 + 摘要状态条 + 压轴 CTA（平板横屏自适应收敛宽度）
                SizedBox(
                  width: isCompactDesktopLayout(context) ? 306 : 368,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _LivePosterPreview(
                          name: previewName,
                          title: previewTitle,
                          tagline: previewTagline,
                          palette: _selectedPalette,
                          portraitSource: _effectivePortraitSource,
                          portraitType: _portraitType,
                          portraitMeta: _portraitMeta,
                          live2dController: _live2dPreviewCtrl,
                          blur: prefs.glassBlur,
                          height: null,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.surfaceGlass.withOpacityCompat(
                            tokens.isDark ? 0.65 : 0.82,
                          ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _selectedPalette.accentColor,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '色盘：${_selectedPalette.name} · 标签 ${_selectedTags.length} 个',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            Text(
                              _enableStatusBar
                                  ? '好感 ${_initialAffinity.round()}'
                                  : '纯剧情',
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w700,
                                color: _selectedPalette.accentColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildSubmitCta(),
                    ],
                  ),
                ),
                const SizedBox(width: 22),
                // 右翼：弹性独立滚动精致分节表单工作台
                Expanded(
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.only(right: 4, bottom: 16),
                    children: _buildFormSections(
                      tokens,
                      prefs,
                      isDesktop: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (tokens.usePortraitBackdrop)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.65, -0.75),
                  radius: 1.4,
                  colors: [
                    _selectedPalette.accentColor.withOpacityCompat(0.24),
                    tokens.scaffoldBg,
                  ],
                ),
              ),
            ),

          SafeArea(
            child: TavernTabletContentConstraint(
              maxWidth: 740,
              horizontalPadding: 16,
              child: Column(
              children: [
                // 顶栏
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 18,
                          color: tokens.primaryText,
                        ),
                        onPressed: () => context.pop(),
                      ),
                      Expanded(
                        child: Text(
                          _isEditing ? '二次编辑角色书' : '创建专属酒馆',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _showJsonImportDialog,
                        icon: Icon(
                          Icons.file_upload_outlined,
                          size: 17,
                          color: _selectedPalette.accentColor,
                        ),
                        label: Text(
                          '导入 JSON',
                          style: TextStyle(
                            fontSize: 13,
                            color: _selectedPalette.accentColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // 表单内容
                Expanded(
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
                    children: [
                      // 1. 实时高清立绘海报卡预览（支持静态图 / 动态 WebP / GIF / 循环 MP4 / 真 Live2D）
                      _LivePosterPreview(
                        name: previewName,
                        title: previewTitle,
                        tagline: previewTagline,
                        palette: _selectedPalette,
                        portraitSource: _effectivePortraitSource,
                        portraitType: _portraitType,
                        portraitMeta: _portraitMeta,
                        live2dController: _live2dPreviewCtrl,
                        blur: prefs.glassBlur,
                      ),
                      const SizedBox(height: 18),
                      ..._buildFormSections(tokens, prefs, isDesktop: false),
                    ],
                  ),
                ),

                // 底部确认按钮
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
                  child: _buildSubmitCta(),
                ),
              ],
            ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LivePosterPreview extends StatelessWidget {
  const _LivePosterPreview({
    required this.name,
    required this.title,
    required this.tagline,
    required this.palette,
    required this.portraitSource,
    required this.portraitType,
    required this.portraitMeta,
    required this.live2dController,
    required this.blur,
    this.height = 212,
  });

  final String name;
  final String title;
  final String tagline;
  final TavernColorPalette palette;
  final String portraitSource;
  final PortraitMediaType portraitType;
  final PortraitMediaMeta portraitMeta;
  final TavernLive2dController live2dController;
  final double blur;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final badgeText = portraitType.isDynamic
        ? portraitType.labelFor(
            format: portraitMeta.format.isNotEmpty
                ? portraitMeta.format
                : PortraitMediaTypeExt.inferFormatFromUrl(portraitSource),
          )
        : null;

    return Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: palette.accentColor.withOpacityCompat(0.48),
          width: 1.1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          TavernPortraitImage(
            source: portraitSource,
            portraitType: portraitType,
            portraitMeta: portraitMeta,
            enableVideo: true,
            enableLive2d: true,
            interactive: portraitMeta.interactive,
            live2dController: live2dController,
            alignment: const Alignment(0, -0.45),
            fallbackColors: palette.gradientColors,
          ),
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.42, 1.0],
                  colors: [
                    Colors.black.withOpacityCompat(0.22),
                    Colors.transparent,
                    Colors.black.withOpacityCompat(0.75),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: 12,
            left: 14,
            right: 14,
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacityCompat(0.48),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '实时海报预览',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.2,
                      color: palette.accentColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (badgeText != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentColor.withOpacityCompat(0.86),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badgeText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.6,
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: GlassSurface(
              blur: blur,
              color: Colors.black.withOpacityCompat(0.48),
              borderColor: Colors.white.withOpacityCompat(0.22),
              borderRadius: BorderRadius.circular(16),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        name,
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.accentColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tagline,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withOpacityCompat(0.88),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FormSectionCard extends StatelessWidget {
  const _FormSectionCard({
    required this.title,
    required this.blur,
    required this.children,
  });

  final String title;
  final double blur;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GlassSurface(
      blur: blur,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(16),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 13),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _LabeledInput extends StatelessWidget {
  const _LabeledInput({
    this.fieldKey,
    required this.label,
    required this.hint,
    required this.controller,
    this.maxLines = 1,
  });

  final Key? fieldKey;
  final String label;
  final String hint;
  final TextEditingController controller;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: tokens.secondaryText,
          ),
        ),
        const SizedBox(height: 6),
        _RawMultilineField(
          key: fieldKey,
          controller: controller,
          hint: hint,
          minLines: 1,
          maxLines: maxLines,
        ),
      ],
    );
  }
}

class _RawMultilineField extends StatelessWidget {
  const _RawMultilineField({
    super.key,
    required this.controller,
    required this.hint,
    required this.minLines,
    required this.maxLines,
  });

  final TextEditingController controller;
  final String hint;
  final int minLines;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return TextField(
      controller: controller,
      minLines: minLines,
      maxLines: maxLines,
      style: TextStyle(fontSize: 14, color: tokens.primaryText, height: 1.45),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(
          fontSize: 13,
          color: tokens.secondaryText.withOpacityCompat(0.7),
        ),
        filled: true,
        fillColor: Colors.black.withOpacityCompat(tokens.isDark ? 0.22 : 0.04),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: tokens.glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: tokens.glassBorder),
        ),
      ),
    );
  }
}

class _MiniInsertButton extends StatelessWidget {
  const _MiniInsertButton({
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      color: tokens.accent.withOpacityCompat(0.16),
      shape: StadiumBorder(
        side: BorderSide(color: tokens.accent.withOpacityCompat(0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3.5),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.2,
              color: tokens.primaryText,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
