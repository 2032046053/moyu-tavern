import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../domain/image_gen_models.dart';
import 'image_gen_controller.dart';

/// 将后端返回的提示词来源标识格式化为易懂的中文标签
String formatImagePromptSourceLabel(String rawSource) {
  final s = rawSource.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('llm_vision:')) {
    final model = s.substring('llm_vision:'.length).trim();
    return model.isNotEmpty ? 'AI 视觉写词 ($model)' : 'AI 视觉写词';
  }
  if (s.startsWith('llm_cinematic:')) {
    final model = s.substring('llm_cinematic:'.length).trim();
    return model.isNotEmpty ? 'AI 意境写词 ($model)' : 'AI 意境写词';
  }
  if (s.startsWith('llm:')) {
    final model = s.substring('llm:'.length).trim();
    return model.isNotEmpty ? 'AI 剧情写词 ($model)' : 'AI 剧情写词';
  }
  switch (s) {
    case 'inline_tag':
      return '正文随文标签';
    case 'fallback':
      return '离线场景提取';
    case 'manual':
      return '手动编辑词';
    case 'local_preview':
      return '本地预览词';
    default:
      return s;
  }
}

/// 解析生图相对路径为可渲染的完整 URL
String resolveIllustrationUrl(String rawUrl) {
  final clean = rawUrl.trim();
  if (clean.isEmpty) return '';
  if (clean.startsWith('http://') ||
      clean.startsWith('https://') ||
      clean.startsWith('data:')) {
    return clean;
  }
  final base = TavernApiClient.instance.baseUrl.replaceAll(RegExp(r'/+$'), '');
  if (clean.startsWith('/')) {
    return '$base$clean';
  }
  return '$base/$clean';
}

// ═══════════════════════════════════════════════════════════════════
// 1. 「🎨 剧情生图与写词工坊」配置面板（嵌入模型中心 Tab 3 + 聊天抽屉弹窗共用）
// ═══════════════════════════════════════════════════════════════════

Future<void> showImageGenSettingsSheet(
  BuildContext context, {
  String characterId = '',
  String characterName = '',
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final tokens = ctx.tavernTokens;
      return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 680,
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.90,
              ),
              child: Container(
                margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated.withValues(alpha: 0.98),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: tokens.accent.withValues(alpha: 0.36),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 12, 10, 8),
                        child: Row(
                          children: [
                            Icon(
                              Icons.palette_rounded,
                              color: tokens.accent,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '🎨 剧情生图与提示词工坊配置',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(ctx).pop(),
                              icon: Icon(
                                Icons.close_rounded,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: tokens.glassBorder),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: ImageGenSettingsPanel(
                            characterId: characterId,
                            characterName: characterName,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class ImageGenSettingsPanel extends ConsumerStatefulWidget {
  const ImageGenSettingsPanel({
    super.key,
    this.characterId = '',
    this.characterName = '',
  });

  final String characterId;
  final String characterName;

  @override
  ConsumerState<ImageGenSettingsPanel> createState() =>
      _ImageGenSettingsPanelState();
}

class _ImageGenSettingsPanelState extends ConsumerState<ImageGenSettingsPanel> {
  late String _channelMode;
  late String _officialModelId;
  late String _customProvider;
  late String _size;
  late String _stylePreset;
  late String _promptFormat;
  late String _promptWriterMode;
  late String _promptWriterChannel;
  late bool _autoGenerate;
  late bool _confirmBeforeGenerate;
  late bool _usePortraitReference;
  late bool _allowNsfwPrompt;
  late int _sdSteps;
  late double _sdCfgScale;

  late final TextEditingController _customUrlCtrl;
  late final TextEditingController _customKeyCtrl;
  late final TextEditingController _customModelCtrl;
  late final TextEditingController _stylePrefixCtrl;
  late final TextEditingController _negativeCtrl;
  late final TextEditingController _writerSysPromptCtrl;
  late final TextEditingController _writerUrlCtrl;
  late final TextEditingController _writerKeyCtrl;
  late final TextEditingController _writerModelCtrl;
  late final TextEditingController _appearanceCtrl;
  final TextEditingController _customModelFilterCtrl = TextEditingController();
  final TextEditingController _writerModelFilterCtrl = TextEditingController();

  bool _syncedFromServer = false;
  bool _userDirty = false;
  bool _customKeyObscured = true;
  bool _writerKeyObscured = true;
  bool _queryingCustomModels = false;
  String? _customQueryNotice;
  bool _customQueryIsError = false;
  List<ImageGenModelOption> _customCandidateModels = const [];
  bool _queryingWriterModels = false;
  String? _writerQueryNotice;
  bool _writerQueryIsError = false;
  List<ImageGenModelOption> _writerCandidateModels = const [];
  String? _panelStatusMessage;
  bool _panelStatusIsError = false;

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(imageGenControllerProvider).config;
    _channelMode = cfg.channelMode;
    _officialModelId = cfg.officialImageModelId;
    _customProvider = cfg.customProvider;
    _size = cfg.size;
    _stylePreset = cfg.stylePreset;
    _promptFormat = cfg.promptFormat;
    _promptWriterMode = cfg.promptWriterMode;
    _promptWriterChannel = cfg.promptWriterChannel;
    _autoGenerate = cfg.autoGenerate;
    _confirmBeforeGenerate = cfg.confirmBeforeGenerate;
    _usePortraitReference = cfg.usePortraitReference;
    _allowNsfwPrompt = cfg.allowNsfwPrompt;
    _sdSteps = cfg.sdSteps.clamp(8, 60);
    _sdCfgScale = cfg.sdCfgScale;

    _customUrlCtrl = TextEditingController(text: cfg.customBaseUrl);
    _customKeyCtrl = TextEditingController();
    _customModelCtrl = TextEditingController(text: cfg.customModel);
    _stylePrefixCtrl = TextEditingController(text: cfg.stylePrefix);
    _negativeCtrl = TextEditingController(text: cfg.negativePrompt);
    _writerSysPromptCtrl =
        TextEditingController(text: cfg.promptWriterSystemPrompt);
    _writerUrlCtrl = TextEditingController(text: cfg.writerBaseUrl);
    _writerKeyCtrl = TextEditingController();
    _writerModelCtrl = TextEditingController(text: cfg.writerModel);
    _appearanceCtrl = TextEditingController(
      text: widget.characterId.isNotEmpty
          ? (cfg.characterAppearances[widget.characterId] ?? '')
          : '',
    );

    Future.microtask(() async {
      await ref
          .read(imageGenControllerProvider.notifier)
          .refreshConfig(characterId: widget.characterId);
      if (!mounted) return;
      _applyConfigToForm(ref.read(imageGenControllerProvider).config);
    });
  }

  void _applyConfigToForm(ImageGenConfigModel cfg) {
    if (_syncedFromServer || _userDirty) return;
    _syncedFromServer = true;
    setState(() {
      _channelMode = cfg.channelMode;
      _officialModelId = cfg.officialImageModelId;
      _customProvider = cfg.customProvider;
      _size = cfg.size;
      _stylePreset = cfg.stylePreset;
      _promptFormat = cfg.promptFormat;
      _promptWriterMode = cfg.promptWriterMode;
      _promptWriterChannel = cfg.promptWriterChannel;
      _autoGenerate = cfg.autoGenerate;
      _confirmBeforeGenerate = cfg.confirmBeforeGenerate;
      _usePortraitReference = cfg.usePortraitReference;
      _allowNsfwPrompt = cfg.allowNsfwPrompt;
      _sdSteps = cfg.sdSteps.clamp(8, 60);
      _sdCfgScale = cfg.sdCfgScale;
      _customUrlCtrl.text = cfg.customBaseUrl;
      _customModelCtrl.text = cfg.customModel;
      _stylePrefixCtrl.text = cfg.stylePrefix;
      _negativeCtrl.text = cfg.negativePrompt;
      _writerSysPromptCtrl.text = cfg.promptWriterSystemPrompt;
      _writerUrlCtrl.text = cfg.writerBaseUrl;
      _writerModelCtrl.text = cfg.writerModel;
      if (widget.characterId.isNotEmpty) {
        _appearanceCtrl.text =
            cfg.characterAppearances[widget.characterId] ?? '';
      }
    });
  }

  @override
  void dispose() {
    _customUrlCtrl.dispose();
    _customKeyCtrl.dispose();
    _customModelCtrl.dispose();
    _stylePrefixCtrl.dispose();
    _negativeCtrl.dispose();
    _writerSysPromptCtrl.dispose();
    _writerUrlCtrl.dispose();
    _writerKeyCtrl.dispose();
    _writerModelCtrl.dispose();
    _appearanceCtrl.dispose();
    _customModelFilterCtrl.dispose();
    _writerModelFilterCtrl.dispose();
    super.dispose();
  }

  void _applyProviderPreset(String kind) {
    _userDirty = true;
    setState(() {
      _customQueryNotice = null;
      _customQueryIsError = false;
      if (kind == 'openai') {
        _customProvider = 'openai';
        _customUrlCtrl.text = 'https://api.openai.com/v1';
        _customModelCtrl.text = 'gpt-image-1';
      } else if (kind == 'siliconflow') {
        _customProvider = 'openai';
        _customUrlCtrl.text = 'https://api.siliconflow.cn/v1';
        _customModelCtrl.text = 'black-forest-labs/FLUX.1-schnell';
      } else if (kind == 'gemini') {
        _customProvider = 'chat_image';
        _customUrlCtrl.text =
            'https://generativelanguage.googleapis.com/v1beta/openai';
        _customModelCtrl.text = 'gemini-2.5-flash-image-preview';
      } else if (kind == 'sd') {
        _customProvider = 'sd_webui';
        _customUrlCtrl.text = 'http://127.0.0.1:7860';
        _customModelCtrl.text = 'default';
        _promptFormat = 'tags';
      } else if (kind == 'reuse_llm') {
        final llmUrl =
            ref.read(authControllerProvider).user?.customLlmBaseUrl.trim() ??
                '';
        if (llmUrl.isNotEmpty) {
          _customUrlCtrl.text = llmUrl;
          _customQueryNotice = '已填入你的对话大模型接口地址，点下方「读取可用模型」即可自动拉取列表。';
        } else {
          _customQueryNotice = '你尚未保存个人对话大模型地址，请直接粘贴中转站 URL。';
          _customQueryIsError = true;
        }
      }
    });
  }

  Future<void> _queryCustomImageModels() async {
    if (_queryingCustomModels) return;
    _userDirty = true;
    setState(() {
      _queryingCustomModels = true;
      _customQueryNotice = null;
      _customQueryIsError = false;
    });
    final res = await ref.read(imageGenControllerProvider.notifier).queryModels(
          target: 'image',
          provider: _customProvider,
          baseUrl: _customUrlCtrl.text.trim(),
          apiKey: _customKeyCtrl.text.trim(),
        );
    if (!mounted) return;
    setState(() {
      _queryingCustomModels = false;
      if (res.error != null) {
        _customQueryIsError = true;
        _customQueryNotice = res.error;
      } else {
        if (res.baseUrl.isNotEmpty &&
            res.baseUrl != _customUrlCtrl.text.trim()) {
          _customUrlCtrl.text = res.baseUrl;
        }
        _customCandidateModels = res.models;
        _customModelFilterCtrl.clear();
        _customQueryIsError = false;
        _customQueryNotice = res.notice.isNotEmpty
            ? res.notice
            : '已读取到 ${res.models.length} 个模型，点击下方卡片即可选中填入。';
      }
    });
  }

  Future<void> _queryWriterModels() async {
    if (_queryingWriterModels) return;
    _userDirty = true;
    setState(() {
      _queryingWriterModels = true;
      _writerQueryNotice = null;
      _writerQueryIsError = false;
    });
    final res = await ref.read(imageGenControllerProvider.notifier).queryModels(
          target: 'writer',
          provider: 'openai',
          baseUrl: _writerUrlCtrl.text.trim(),
          apiKey: _writerKeyCtrl.text.trim(),
        );
    if (!mounted) return;
    setState(() {
      _queryingWriterModels = false;
      if (res.error != null) {
        _writerQueryIsError = true;
        _writerQueryNotice = res.error;
      } else {
        if (res.baseUrl.isNotEmpty &&
            res.baseUrl != _writerUrlCtrl.text.trim()) {
          _writerUrlCtrl.text = res.baseUrl;
        }
        _writerCandidateModels = res.models;
        _writerModelFilterCtrl.clear();
        _writerQueryIsError = false;
        _writerQueryNotice = res.notice.isNotEmpty
            ? res.notice
            : '已读取到 ${res.models.length} 个写词模型，点击即可一键填入。';
      }
    });
  }

  Future<void> _saveAll() async {
    _userDirty = true;
    setState(() {
      _panelStatusMessage = null;
      _panelStatusIsError = false;
    });
    try {
      await ref.read(imageGenControllerProvider.notifier).saveConfig({
        'channelMode': _channelMode,
        'officialImageModelId': _officialModelId,
        'customProvider': _customProvider,
        'customBaseUrl': _customUrlCtrl.text.trim(),
        if (_customKeyCtrl.text.trim().isNotEmpty)
          'customApiKey': _customKeyCtrl.text.trim(),
        'customModel': _customModelCtrl.text.trim(),
        'size': _size,
        'stylePreset': _stylePreset,
        'stylePrefix': _stylePrefixCtrl.text.trim(),
        'negativePrompt': _negativeCtrl.text.trim(),
        'promptFormat': _promptFormat,
        'promptWriterMode': _promptWriterMode,
        'promptWriterSystemPrompt': _writerSysPromptCtrl.text.trim(),
        'promptWriterChannel': _promptWriterChannel,
        'writerBaseUrl': _writerUrlCtrl.text.trim(),
        if (_writerKeyCtrl.text.trim().isNotEmpty)
          'writerApiKey': _writerKeyCtrl.text.trim(),
        'writerModel': _writerModelCtrl.text.trim(),
        'autoGenerate': _autoGenerate,
        'confirmBeforeGenerate': _confirmBeforeGenerate,
        'usePortraitReference': _usePortraitReference,
        'allowNsfwPrompt': _allowNsfwPrompt,
        'sdSteps': _sdSteps.clamp(8, 60),
        'sdCfgScale': _sdCfgScale,
      });
      if (widget.characterId.isNotEmpty) {
        await ref
            .read(imageGenControllerProvider.notifier)
            .saveCharacterAppearance(
              widget.characterId,
              _appearanceCtrl.text.trim(),
            );
      }
      _customKeyCtrl.clear();
      _writerKeyCtrl.clear();
      if (!mounted) return;
      setState(() {
        _panelStatusIsError = false;
        _panelStatusMessage = '🎨 剧情生图与提示词配置已保存！';
      });
      if (ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('🎨 剧情生图与提示词配置已保存！'),
              duration: Duration(seconds: 3),
              persist: false,
            ),
          );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _panelStatusIsError = true;
        _panelStatusMessage = '保存生图配置失败：$e';
      });
      if (ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('保存生图配置失败：$e'),
              duration: const Duration(seconds: 4),
              persist: false,
              showCloseIcon: true,
            ),
          );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final imgState = ref.watch(imageGenControllerProvider);
    final cfg = imgState.config;

    return Column(
      key: const Key('image_gen_settings_panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 通道选择：官方按张扣费 vs 自带 API
        _SectionCard(
          title: '1. 生图模型通道（双通道自由切换）',
          subtitle: '支持官方按张扣费生图模型，或绑定你自己的中转站 / Gemini 返图 / 本地 SD WebUI',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    key: const Key('img_channel_official_chip'),
                    selected: _channelMode == 'official',
                    label: const Text('💎 官方生图模型（钱包按张扣费）'),
                    onSelected: (_) => setState(() {
                      _userDirty = true;
                      _channelMode = 'official';
                    }),
                  ),
                  ChoiceChip(
                    key: const Key('img_channel_custom_chip'),
                    selected: _channelMode == 'custom',
                    label: const Text('🔑 自带生图 API（免钱包扣费）'),
                    onSelected: (_) => setState(() {
                      _userDirty = true;
                      _channelMode = 'custom';
                    }),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_channelMode == 'official') ...[
                if (imgState.officialModels.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.primaryText.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '管理员暂未在后台添加官方生图模型，你可以直接切到「自带生图 API」绑定任意中转站 / 硅基流动 / Gemini 返图 / 本地 SD WebUI。',
                          style: TextStyle(
                            fontSize: 12.4,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonalIcon(
                          onPressed: () => setState(() {
                            _userDirty = true;
                            _channelMode = 'custom';
                          }),
                          icon: const Icon(Icons.key_rounded, size: 16),
                          label: const Text('立即切到「自带生图 API」'),
                        ),
                      ],
                    ),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: imgState.officialModels.map((m) {
                      final active = (_officialModelId.isEmpty &&
                              imgState.officialModels.first.id == m.id) ||
                          _officialModelId == m.id;
                      return ChoiceChip(
                        selected: active,
                        label: Text(
                          '${m.displayName} · ¥${m.pricePerImage.toStringAsFixed(2)}/张',
                        ),
                        onSelected: (_) => setState(() {
                          _userDirty = true;
                          _officialModelId = m.id;
                          if (m.defaultSize.isNotEmpty) _size = m.defaultSize;
                        }),
                      );
                    }).toList(),
                  ),
              ] else ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ActionChip(
                      label: const Text('OpenAI / Flux 兼容'),
                      onPressed: () => _applyProviderPreset('openai'),
                    ),
                    ActionChip(
                      label: const Text('硅基流动 FLUX'),
                      onPressed: () => _applyProviderPreset('siliconflow'),
                    ),
                    ActionChip(
                      label: const Text('Gemini / Nano Banana 返图'),
                      onPressed: () => _applyProviderPreset('gemini'),
                    ),
                    ActionChip(
                      label: const Text('本地 SD WebUI'),
                      onPressed: () => _applyProviderPreset('sd'),
                    ),
                    ActionChip(
                      label: const Text('复用我的对话中转地址'),
                      onPressed: () => _applyProviderPreset('reuse_llm'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final p in const [
                      ('openai', 'OpenAI Images 协议'),
                      ('chat_image', '多模态聊天返图协议'),
                      ('sd_webui', 'SD WebUI (A1111/Forge)'),
                    ])
                      ChoiceChip(
                        selected: _customProvider == p.$1,
                        label: Text(p.$2),
                        onSelected: (_) => setState(() {
                          _userDirty = true;
                          _customProvider = p.$1;
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('img_custom_url_input'),
                  controller: _customUrlCtrl,
                  onChanged: (_) => _userDirty = true,
                  decoration: const InputDecoration(
                    labelText: '生图接口 Base URL',
                    hintText: 'https://api.openai.com/v1 或 http://127.0.0.1:7860',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('img_custom_key_input'),
                  controller: _customKeyCtrl,
                  obscureText: _customKeyObscured,
                  onChanged: (_) => _userDirty = true,
                  decoration: InputDecoration(
                    labelText: cfg.hasCustomApiKey
                        ? 'API Key（已保存 ${cfg.customApiKeyMask}，留空保持不变）'
                        : 'API Key（SD WebUI 本地可留空）',
                    hintText: 'sk-...',
                    isDense: true,
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: _customKeyObscured ? '显示密钥' : '隐藏密钥',
                      icon: Icon(
                        _customKeyObscured
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      onPressed: () => setState(
                        () => _customKeyObscured = !_customKeyObscured,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 40,
                  child: OutlinedButton.icon(
                    key: const Key('img_query_custom_models_btn'),
                    onPressed:
                        _queryingCustomModels ? null : _queryCustomImageModels,
                    icon: _queryingCustomModels
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.manage_search_rounded, size: 18),
                    label: Text(
                      _queryingCustomModels
                          ? '正在读取该 API 下的可用生图模型…'
                          : '🔍 读取该 API 下的可用生图模型',
                    ),
                  ),
                ),
                if (_customQueryNotice != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: (_customQueryIsError
                              ? Colors.redAccent
                              : tokens.accent)
                          .withValues(alpha: 0.11),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: (_customQueryIsError
                                ? Colors.redAccent
                                : tokens.accent)
                            .withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      _customQueryNotice!,
                      style: TextStyle(
                        fontSize: 12,
                        color: _customQueryIsError
                            ? Colors.redAccent
                            : tokens.primaryText,
                      ),
                    ),
                  ),
                ],
                if (_customCandidateModels.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  if (_customCandidateModels.length > 8) ...[
                    TextField(
                      controller: _customModelFilterCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search_rounded, size: 17),
                        hintText: '搜索筛选模型名（如 flux / gemini / gpt-image / banana）',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 168),
                    child: SingleChildScrollView(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: _customCandidateModels
                            .where((m) {
                              final q =
                                  _customModelFilterCtrl.text.trim().toLowerCase();
                              if (q.isEmpty) return true;
                              return m.id.toLowerCase().contains(q) ||
                                  m.displayLabel.toLowerCase().contains(q);
                            })
                            .take(60)
                            .map((m) {
                              final isPicked =
                                  _customModelCtrl.text.trim() == m.id;
                              return ChoiceChip(
                                selected: isPicked,
                                label: Text(
                                  m.recommended
                                      ? '🎨 ${m.displayLabel}'
                                      : m.displayLabel,
                                  style: const TextStyle(fontSize: 11.8),
                                ),
                                onSelected: (_) => setState(() {
                                  _userDirty = true;
                                  _customModelCtrl.text = m.id;
                                  if (m.suggestedProvider == 'chat_image' ||
                                      m.suggestedProvider == 'openai' ||
                                      m.suggestedProvider == 'sd_webui') {
                                    _customProvider = m.suggestedProvider;
                                  }
                                }),
                              );
                            })
                            .toList(),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const Key('img_custom_model_input'),
                  controller: _customModelCtrl,
                  onChanged: (_) => _userDirty = true,
                  decoration: const InputDecoration(
                    labelText: '生图模型 ID（可点上方一键读取，也可手动填写）',
                    hintText:
                        '例如 gpt-image-1 / flux-pro / gemini-2.5-flash-image',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                if (_customProvider == 'sd_webui') ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'SD 采样步数：${_sdSteps.clamp(8, 60)} 步',
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: _sdSteps.toDouble().clamp(8.0, 60.0),
                          min: 8,
                          max: 60,
                          divisions: 52,
                          onChanged: (v) => setState(() {
                            _userDirty = true;
                            _sdSteps = v.round().clamp(8, 60);
                          }),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 10),
              Text(
                '默认画幅比例',
                style: TextStyle(
                  fontSize: 12.4,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final s in const [
                    ('832x1216', '📱 竖版立绘 2:3'),
                    ('1024x1024', '⬜ 经典方图 1:1'),
                    ('1216x832', '🎬 横版剧照 16:9'),
                  ])
                    ChoiceChip(
                      selected: _size == s.$1,
                      label: Text(s.$2),
                      onSelected: (_) => setState(() => _size = s.$1),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. 生图提示词编排器（两段式写词 vs 正文隐藏标签）
        _SectionCard(
          title: '2. 生图提示词写词模块（Prompt Writer）',
          subtitle: '决定如何根据当前故事自动编写画面提示词并喂入生图模型',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    key: const Key('img_writer_mode_separate'),
                    selected: _promptWriterMode == 'separate',
                    label: const Text('🧠 独立画师写词模型（质量最高）'),
                    onSelected: (_) =>
                        setState(() => _promptWriterMode = 'separate'),
                  ),
                  ChoiceChip(
                    key: const Key('img_writer_mode_inline'),
                    selected: _promptWriterMode == 'inline_tag',
                    label: const Text('⚡ 正文隐藏 <img_prompt> 标签（省一次调用）'),
                    onSelected: (_) =>
                        setState(() => _promptWriterMode = 'inline_tag'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    selected: _promptFormat == 'natural',
                    label: const Text('自然语言提示词（Flux / GPT / Gemini）'),
                    onSelected: (_) =>
                        setState(() => _promptFormat = 'natural'),
                  ),
                  ChoiceChip(
                    selected: _promptFormat == 'tags',
                    label: const Text('Danbooru 标签流（SD / NovelAI）'),
                    onSelected: (_) => setState(() => _promptFormat = 'tags'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _autoGenerate,
                onChanged: (v) => setState(() => _autoGenerate = v),
                title: Text(
                  '✨ 每轮剧情回复完成后自动喂图生成插画',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  '开启后每轮 AI 回复结束会自动触发写词并生图挂载在消息下方',
                  style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
                ),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _confirmBeforeGenerate,
                onChanged: (v) => setState(() => _confirmBeforeGenerate = v),
                title: Text(
                  '✏️ 手动点击画插画时，先预览微调提示词再开始绘制',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              SwitchListTile.adaptive(
                key: const Key('img_use_portrait_ref_switch'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _usePortraitReference,
                onChanged: (v) => setState(() {
                  _userDirty = true;
                  _usePortraitReference = v;
                }),
                title: Text(
                  '🖼️ 参考当前角色立绘生图（更换立绘后自动同步）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  '仅参考当前立绘的五官、发色与瞳色，场景环境、光影与动作仍严格跟随当前剧情',
                  style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
                ),
              ),
              SwitchListTile.adaptive(
                key: const Key('img_allow_nsfw_prompt_switch'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _allowNsfwPrompt,
                onChanged: (v) => setState(() {
                  _userDirty = true;
                  _allowNsfwPrompt = v;
                }),
                title: Text(
                  '🔥 按剧情上下文自动写入 NSFW 画面元素',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  '开启后若当前成年角色剧情含亲密/成人情节，自动如实写入对应英文或 Danbooru 画面词（适配 NSFW 生图模型）；日常剧情仍生成普通画面',
                  style: TextStyle(fontSize: 11.6, color: tokens.secondaryText),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '画风预设（点击自动套用画风正面词与负面防崩词）',
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: imgState.stylePresets.map((preset) {
                  return ChoiceChip(
                    selected: _stylePreset == preset.id,
                    label: Text(preset.label),
                    onSelected: (_) => setState(() {
                      _stylePreset = preset.id;
                      if (preset.prefix.isNotEmpty) {
                        _stylePrefixCtrl.text = preset.prefix;
                      }
                      if (preset.negative.isNotEmpty) {
                        _negativeCtrl.text = preset.negative;
                      }
                    }),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _stylePrefixCtrl,
                maxLines: 2,
                style: TextStyle(fontSize: 12.6, color: tokens.primaryText),
                decoration: const InputDecoration(
                  labelText: '全局画风正面词前缀 (Style Prefix)',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _negativeCtrl,
                maxLines: 2,
                style: TextStyle(fontSize: 12.6, color: tokens.primaryText),
                decoration: const InputDecoration(
                  labelText: '全局防崩负面词 (Negative Prompt)',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              if (widget.characterId.isNotEmpty) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _appearanceCtrl,
                  maxLines: 2,
                  style: TextStyle(fontSize: 12.6, color: tokens.primaryText),
                  decoration: InputDecoration(
                    labelText:
                        '👤 ${widget.characterName.isNotEmpty ? widget.characterName : "当前角色"} 外貌固定锚点词（防崩脸/换衣）',
                    hintText:
                        '例如 1girl, silver long hair, amber eyes, white fox ears, red-white kimono',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  '高级：自定义写词系统提示词 & 独立写词小模型',
                  style: TextStyle(
                    fontSize: 12.8,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                children: [
                  TextField(
                    controller: _writerSysPromptCtrl,
                    maxLines: 4,
                    style: TextStyle(fontSize: 12.2, color: tokens.primaryText),
                    decoration: const InputDecoration(
                      labelText: '自定义写词 System Prompt（留空使用内置专家模板）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        selected: _promptWriterChannel == 'follow_chat',
                        label: const Text('写词复用当前对话模型'),
                        onSelected: (_) => setState(
                          () => _promptWriterChannel = 'follow_chat',
                        ),
                      ),
                      ChoiceChip(
                        selected: _promptWriterChannel == 'custom',
                        label: const Text('绑定独立便宜写词模型'),
                        onSelected: (_) =>
                            setState(() => _promptWriterChannel = 'custom'),
                      ),
                    ],
                  ),
                  if (_promptWriterChannel == 'custom') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: _writerUrlCtrl,
                      onChanged: (_) => _userDirty = true,
                      decoration: const InputDecoration(
                        labelText: '写词模型 Base URL',
                        hintText: 'https://api.deepseek.com/v1',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _writerKeyCtrl,
                      obscureText: _writerKeyObscured,
                      onChanged: (_) => _userDirty = true,
                      decoration: InputDecoration(
                        labelText: cfg.hasWriterApiKey
                            ? '写词 API Key（已保存 ${cfg.writerApiKeyMask}，留空保持）'
                            : '写词 API Key',
                        isDense: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _writerKeyObscured
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            size: 18,
                          ),
                          onPressed: () => setState(
                            () => _writerKeyObscured = !_writerKeyObscured,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 38,
                      child: OutlinedButton.icon(
                        key: const Key('img_query_writer_models_btn'),
                        onPressed:
                            _queryingWriterModels ? null : _queryWriterModels,
                        icon: _queryingWriterModels
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.manage_search_rounded, size: 17),
                        label: Text(
                          _queryingWriterModels
                              ? '正在读取写词模型…'
                              : '🔍 读取写词 API 可用模型',
                        ),
                      ),
                    ),
                    if (_writerQueryNotice != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _writerQueryNotice!,
                        style: TextStyle(
                          fontSize: 11.8,
                          color: _writerQueryIsError
                              ? Colors.redAccent
                              : tokens.secondaryText,
                        ),
                      ),
                    ],
                    if (_writerCandidateModels.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      if (_writerCandidateModels.length > 8) ...[
                        TextField(
                          controller: _writerModelFilterCtrl,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search_rounded, size: 16),
                            hintText: '筛选写词模型名…',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 6),
                      ],
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 130),
                        child: SingleChildScrollView(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: _writerCandidateModels
                                .where((m) {
                                  final q = _writerModelFilterCtrl.text
                                      .trim()
                                      .toLowerCase();
                                  return q.isEmpty ||
                                      m.id.toLowerCase().contains(q);
                                })
                                .take(50)
                                .map((m) {
                                  return ChoiceChip(
                                    selected:
                                        _writerModelCtrl.text.trim() == m.id,
                                    label: Text(
                                      m.displayLabel,
                                      style: const TextStyle(fontSize: 11.6),
                                    ),
                                    onSelected: (_) => setState(() {
                                      _userDirty = true;
                                      _writerModelCtrl.text = m.id;
                                    }),
                                  );
                                })
                                .toList(),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    TextField(
                      controller: _writerModelCtrl,
                      onChanged: (_) => _userDirty = true,
                      decoration: const InputDecoration(
                        labelText: '写词模型 ID',
                        hintText: 'deepseek-chat / gpt-4o-mini / gemini-2.5-flash',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                ],
              ),
            ],
          ),
        ),
        if (_panelStatusMessage != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: (_panelStatusIsError ? Colors.redAccent : tokens.accent)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: (_panelStatusIsError ? Colors.redAccent : tokens.accent)
                    .withValues(alpha: 0.36),
              ),
            ),
            child: Text(
              _panelStatusMessage!,
              style: TextStyle(
                fontSize: 12.4,
                fontWeight: FontWeight.w600,
                color: _panelStatusIsError
                    ? Colors.redAccent
                    : tokens.primaryText,
              ),
            ),
          ),
        ],
        const SizedBox(height: 14),
        FilledButton.icon(
          key: const Key('img_save_config_btn'),
          onPressed: imgState.saving ? null : _saveAll,
          style: FilledButton.styleFrom(
            backgroundColor: tokens.accent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 13),
          ),
          icon: imgState.saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.save_rounded, size: 18),
          label: Text(imgState.saving ? '正在保存…' : '保存剧情生图与写词配置'),
        ),
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.primaryText.withValues(alpha: tokens.isDark ? 0.05 : 0.03),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 14.2,
                fontWeight: FontWeight.w800,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              subtitle,
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 2. 两段式「🎨 为此幕绘制剧情插画」创作弹窗（写词预览微调 -> 喂入生图模型）
// ═══════════════════════════════════════════════════════════════════

Future<void> showStoryIllustrationComposerSheet(
  BuildContext context, {
  required String chatId,
  required String messageId,
  required String characterId,
  required String characterName,
  required Color accentColor,
  required String sceneText,
  String initialPrompt = '',
  String initialNegative = '',
  String referencePortraitUrl = '',
  String alternateBackgroundUrl = '',
  Map<String, dynamic>? statusData,
  required ValueChanged<MessageIllustrationItem> onIllustrationGenerated,
  VoidCallback? onWalletBalanceChanged,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _StoryIllustrationComposerSheet(
      chatId: chatId,
      messageId: messageId,
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      sceneText: sceneText,
      initialPrompt: initialPrompt,
      initialNegative: initialNegative,
      referencePortraitUrl: referencePortraitUrl,
      alternateBackgroundUrl: alternateBackgroundUrl,
      statusData: statusData,
      onIllustrationGenerated: onIllustrationGenerated,
      onWalletBalanceChanged: onWalletBalanceChanged,
    ),
  );
}

class _StoryIllustrationComposerSheet extends ConsumerStatefulWidget {
  const _StoryIllustrationComposerSheet({
    required this.chatId,
    required this.messageId,
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    required this.sceneText,
    required this.initialPrompt,
    required this.initialNegative,
    this.referencePortraitUrl = '',
    this.alternateBackgroundUrl = '',
    this.statusData,
    required this.onIllustrationGenerated,
    this.onWalletBalanceChanged,
  });

  final String chatId;
  final String messageId;
  final String characterId;
  final String characterName;
  final Color accentColor;
  final String sceneText;
  final String initialPrompt;
  final String initialNegative;
  final String referencePortraitUrl;
  final String alternateBackgroundUrl;
  final Map<String, dynamic>? statusData;
  final ValueChanged<MessageIllustrationItem> onIllustrationGenerated;
  final VoidCallback? onWalletBalanceChanged;

  @override
  ConsumerState<_StoryIllustrationComposerSheet> createState() =>
      _StoryIllustrationComposerSheetState();
}

class _StoryIllustrationComposerSheetState
    extends ConsumerState<_StoryIllustrationComposerSheet> {
  late final TextEditingController _promptCtrl;
  late final TextEditingController _negativeCtrl;
  late final TextEditingController _extraCtrl;
  late final TextEditingController _appearanceCtrl;
  String _size = '832x1216';
  String _promptSource = '';
  bool _usePortraitReference = true;
  bool _useAlternateBackground = false;
  bool _drafting = false;
  bool _rendering = false;
  String? _composerError;

  String get _effectiveReferencePortraitUrl {
    if (!_usePortraitReference) return '';
    final primary = widget.referencePortraitUrl.trim();
    final alt = widget.alternateBackgroundUrl.trim();
    if (_useAlternateBackground && alt.isNotEmpty) return alt;
    if (primary.isNotEmpty) return primary;
    return alt;
  }

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(imageGenControllerProvider).config;
    _size = cfg.size;
    _usePortraitReference = cfg.usePortraitReference;
    _promptCtrl = TextEditingController(text: widget.initialPrompt);
    _negativeCtrl = TextEditingController(
      text: widget.initialNegative.isNotEmpty
          ? widget.initialNegative
          : cfg.negativePrompt,
    );
    _extraCtrl = TextEditingController();
    _appearanceCtrl = TextEditingController(
      text: cfg.characterAppearances[widget.characterId] ?? '',
    );

    Future.microtask(() async {
      await ref
          .read(imageGenControllerProvider.notifier)
          .refreshConfig(characterId: widget.characterId);
      if (!mounted) return;
      final latestCfg = ref.read(imageGenControllerProvider).config;
      if (_appearanceCtrl.text.isEmpty) {
        _appearanceCtrl.text =
            latestCfg.characterAppearances[widget.characterId] ?? '';
      }
      if (_negativeCtrl.text.isEmpty) {
        _negativeCtrl.text = latestCfg.negativePrompt;
      }
      _size = latestCfg.size;
      _usePortraitReference = latestCfg.usePortraitReference;
      if (_promptCtrl.text.trim().isEmpty) {
        await _runPromptWriter(forceRedraft: false);
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _promptCtrl.dispose();
    _negativeCtrl.dispose();
    _extraCtrl.dispose();
    _appearanceCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveAppearanceIfChanged() async {
    final val = _appearanceCtrl.text.trim();
    final existing = ref
            .read(imageGenControllerProvider)
            .config
            .characterAppearances[widget.characterId] ??
        '';
    if (val != existing) {
      await ref
          .read(imageGenControllerProvider.notifier)
          .saveCharacterAppearance(widget.characterId, val);
    }
  }

  Future<void> _runPromptWriter({bool forceRedraft = true}) async {
    if (_drafting) return;
    setState(() {
      _drafting = true;
      _composerError = null;
    });
    try {
      await _saveAppearanceIfChanged();
      final draft = await ref
          .read(imageGenControllerProvider.notifier)
          .draftPrompt(
            chatId: widget.chatId,
            messageId: widget.messageId,
            characterId: widget.characterId,
            sceneText: widget.sceneText,
            extraInstruction: _extraCtrl.text.trim(),
            referencePortraitUrl: _effectiveReferencePortraitUrl,
            usePortraitReference: _usePortraitReference,
            forceRedraft: forceRedraft,
            statusData: widget.statusData,
          );
      if (!mounted) return;
      setState(() {
        _promptCtrl.text = draft.prompt;
        if (draft.negativePrompt.isNotEmpty) {
          _negativeCtrl.text = draft.negativePrompt;
        }
        _promptSource = draft.source;
      });
    } catch (e) {
      if (!mounted) return;
      // 弹窗内已有红框错误展示（_composerError），不再在底层被遮挡的 Scaffold 弹出无法触发计时的 SnackBar
      setState(() => _composerError = '写词失败：$e');
    } finally {
      if (mounted) setState(() => _drafting = false);
    }
  }

  Future<void> _runGenerateImage() async {
    if (_rendering) return;
    setState(() {
      _rendering = true;
      _composerError = null;
    });
    try {
      await _saveAppearanceIfChanged();
      final res = await ref
          .read(imageGenControllerProvider.notifier)
          .generateIllustration(
            chatId: widget.chatId,
            messageId: widget.messageId,
            characterId: widget.characterId,
            prompt: _promptCtrl.text.trim(),
            negativePrompt: _negativeCtrl.text.trim(),
            sceneText: widget.sceneText,
            extraInstruction: _extraCtrl.text.trim(),
            size: _size,
            referencePortraitUrl: _effectiveReferencePortraitUrl,
            usePortraitReference: _usePortraitReference,
            statusData: widget.statusData,
          );
      widget.onIllustrationGenerated(res.illustration);
      if (res.cost > 0) {
        widget.onWalletBalanceChanged?.call();
      }
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop();
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 4),
            persist: false,
            content: Text(
              res.cost > 0
                  ? '🎨 剧情插画绘制完成！（扣除 ¥${res.cost.toStringAsFixed(2)}，余额 ¥${res.balanceAfter.toStringAsFixed(2)}）'
                  : '🎨 剧情插画绘制完成并已挂在消息下方！',
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      // 弹窗内已有红框错误展示（_composerError），避免底层路由非当前页面导致 SnackBar 计时器挂起不消失
      setState(() => _composerError = '生图失败：$e');
    } finally {
      if (mounted) setState(() => _rendering = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final imgState = ref.watch(imageGenControllerProvider);
    final cfg = imgState.config;
    final activeOfficial = imgState.activeOfficialModel;
    final channelSummary = cfg.channelMode == 'official'
        ? (activeOfficial != null
            ? '💎 官方生图：${activeOfficial.displayName}（¥${activeOfficial.pricePerImage.toStringAsFixed(2)}/张）'
            : '⚠️ 尚未配置官方生图模型，请点右上角配置自带 API')
        : '🔑 自带生图 API：${cfg.customModel.isNotEmpty ? cfg.customModel : cfg.customProvider}';

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 600,
              maxHeight: MediaQuery.sizeOf(context).height * 0.90,
            ),
            child: Container(
              key: const Key('story_illustration_composer_sheet'),
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.98),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: widget.accentColor.withValues(alpha: 0.42),
                ),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.brush_rounded,
                            color: widget.accentColor,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '🎨 两段式剧情插画 · ${widget.characterName}',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () => showImageGenSettingsSheet(
                              context,
                              characterId: widget.characterId,
                              characterName: widget.characterName,
                            ),
                            icon: const Icon(Icons.tune_rounded, size: 16),
                            label: const Text('接口配置'),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: widget.accentColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: widget.accentColor.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Text(
                          channelSummary,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      if (widget.referencePortraitUrl.trim().isNotEmpty ||
                          widget.alternateBackgroundUrl.trim().isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          key: const Key('composer_reference_portrait_card'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.primaryText
                                .withValues(alpha: tokens.isDark ? 0.05 : 0.03),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: tokens.glassBorder),
                          ),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: SizedBox(
                                  width: 44,
                                  height: 56,
                                  child: _effectiveReferencePortraitUrl.isNotEmpty
                                      ? TavernPortraitImage(
                                          source: _effectiveReferencePortraitUrl,
                                          fit: BoxFit.cover,
                                          fallbackColors: [
                                            widget.accentColor
                                                .withValues(alpha: 0.4),
                                            tokens.scaffoldBg,
                                          ],
                                        )
                                      : ColoredBox(
                                          color: tokens.glassBorder,
                                          child: Icon(
                                            Icons.image_not_supported_outlined,
                                            size: 18,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _usePortraitReference
                                          ? (_useAlternateBackground
                                              ? '当前参考图：自定义剧场背景'
                                              : '当前生图参考立绘（已实时同步）')
                                          : '已关闭立绘参考（仅按文本描述绘制）',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.2,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _usePortraitReference
                                          ? '仅保留角色五官发色瞳色，场景与光影 100% 跟随当前剧情'
                                          : '开启后写词与生图将参考角色当前立绘外貌',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.2,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                    if (widget.referencePortraitUrl
                                            .trim()
                                            .isNotEmpty &&
                                        widget.alternateBackgroundUrl
                                            .trim()
                                            .isNotEmpty &&
                                        widget.referencePortraitUrl.trim() !=
                                            widget.alternateBackgroundUrl
                                                .trim()) ...[
                                      const SizedBox(height: 4),
                                      InkWell(
                                        onTap: () => setState(() {
                                          _usePortraitReference = true;
                                          _useAlternateBackground =
                                              !_useAlternateBackground;
                                        }),
                                        child: Text(
                                          _useAlternateBackground
                                              ? '切回角色立绘'
                                              : '改用自定义背景图参考',
                                          style: TextStyle(
                                            fontSize: 11.2,
                                            fontWeight: FontWeight.w700,
                                            color: widget.accentColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              Switch.adaptive(
                                key: const Key('composer_use_portrait_ref_switch'),
                                value: _usePortraitReference,
                                activeThumbColor: widget.accentColor,
                                onChanged: (v) => setState(
                                  () => _usePortraitReference = v,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      TextField(
                        key: const Key('composer_appearance_input'),
                        controller: _appearanceCtrl,
                        maxLines: 2,
                        style: TextStyle(
                          fontSize: 12.4,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          labelText:
                              '👤 ${widget.characterName} 固定外貌锚点词（自动防崩脸，保存后持久生效）',
                          hintText:
                              '例如 1girl, silver hair, amber fox ears, red-white miko kimono',
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _extraCtrl,
                              style: TextStyle(
                                fontSize: 12.6,
                                color: tokens.primaryText,
                              ),
                              decoration: const InputDecoration(
                                labelText: '可选画面补充要求（镜头/服装/动作）',
                                hintText: '例如：特写微红脸颊、雨夜暖黄灯光、逆光发丝…',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            key: const Key('composer_redraft_prompt_btn'),
                            onPressed: _drafting
                                ? null
                                : () => _runPromptWriter(forceRedraft: true),
                            icon: _drafting
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.auto_fix_high_rounded,
                                    size: 16),
                            label: Text(_drafting ? '写词中…' : 'AI 写词'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        key: const Key('composer_prompt_input'),
                        controller: _promptCtrl,
                        minLines: 4,
                        maxLines: 6,
                        style: TextStyle(
                          fontSize: 12.8,
                          height: 1.45,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          labelText: _promptSource.isNotEmpty
                              ? '第 1 步 · 生图正向提示词（来源：${formatImagePromptSourceLabel(_promptSource)}，可自由微调）'
                              : '第 1 步 · 生图正向提示词（即将喂入生图模型）',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _negativeCtrl,
                        maxLines: 2,
                        style: TextStyle(
                          fontSize: 12.2,
                          color: tokens.secondaryText,
                        ),
                        decoration: const InputDecoration(
                          labelText: '负面防崩词 (Negative Prompt)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final s in const [
                            ('832x1216', '📱 竖版 2:3'),
                            ('1024x1024', '⬜ 方图 1:1'),
                            ('1216x832', '🎬 横版 CG'),
                          ])
                            ChoiceChip(
                              selected: _size == s.$1,
                              label: Text(s.$2),
                              onSelected: (_) => setState(() => _size = s.$1),
                            ),
                        ],
                      ),
                      if (_composerError != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          constraints: const BoxConstraints(maxHeight: 120),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.redAccent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: Colors.redAccent.withValues(alpha: 0.40),
                            ),
                          ),
                          child: SingleChildScrollView(
                            child: Text(
                              _composerError!,
                              style: const TextStyle(
                                fontSize: 12.2,
                                color: Colors.redAccent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        key: const Key('composer_generate_image_btn'),
                        onPressed:
                            (_rendering || _drafting) ? null : _runGenerateImage,
                        style: FilledButton.styleFrom(
                          backgroundColor: widget.accentColor,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        icon: _rendering
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.auto_awesome_rounded, size: 18),
                        label: Text(
                          _rendering
                              ? '正在喂入生图模型绘制插画…'
                              : '第 2 步 · 喂入生图模型开始绘制',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 3. 消息内嵌剧情插画 CG 展廊 + 全屏高清灯箱
// ═══════════════════════════════════════════════════════════════════

/// 通用剧情插画大图灯箱弹窗（消息气泡、Galgame 舞台、剧目场记本共用）
Future<void> showIllustrationLightbox(
  BuildContext context, {
  required MessageIllustrationItem item,
  required Color accentColor,
  ValueChanged<MessageIllustrationItem>? onRegenerateWithPrompt,
  ValueChanged<String>? onUseAsBackground,
  ValueChanged<MessageIllustrationItem>? onDeleteIllustration,
}) async {
  final fullUrl = resolveIllustrationUrl(item.url);
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final tokens = ctx.tavernTokens;
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Container(
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: 0.98),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: accentColor.withValues(alpha: 0.45),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: Container(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(ctx).height * 0.62,
                    ),
                    color: Colors.black,
                    child: InteractiveViewer(
                      minScale: 0.8,
                      maxScale: 3.0,
                      child: TavernPortraitImage(
                        source: fullUrl,
                        fit: BoxFit.contain,
                        enableVideo: false,
                        enableAnimation: false,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '🎨 剧情插画 | ${item.model.isNotEmpty ? item.model : item.provider} (${item.size})'
                              '${item.promptSource.isNotEmpty ? " | ${formatImagePromptSourceLabel(item.promptSource)}" : ""}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.2,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: const Icon(Icons.close_rounded, size: 19),
                          ),
                        ],
                      ),
                      if (item.prompt.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: tokens.primaryText.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: SelectableText(
                            item.prompt,
                            maxLines: 4,
                            style: TextStyle(
                              fontSize: 11.8,
                              height: 1.45,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: item.prompt),
                              );
                              if (ctx.mounted) {
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  const SnackBar(content: Text('已复制生图提示词')),
                                );
                              }
                            },
                            icon: const Icon(Icons.copy_rounded, size: 15),
                            label: const Text('复制提示词'),
                          ),
                          if (onRegenerateWithPrompt != null)
                            FilledButton.tonalIcon(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                onRegenerateWithPrompt(item);
                              },
                              icon: const Icon(Icons.edit_rounded, size: 15),
                              label: const Text('改词重画'),
                            ),
                          if (onUseAsBackground != null)
                            FilledButton.tonalIcon(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                onUseAsBackground(fullUrl);
                              },
                              icon: const Icon(
                                Icons.wallpaper_rounded,
                                size: 15,
                              ),
                              label: const Text('设为当前背景'),
                            ),
                          if (onDeleteIllustration != null)
                            TextButton.icon(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                onDeleteIllustration(item);
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.redAccent,
                              ),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 16,
                              ),
                              label: const Text('删除'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class MessageIllustrationsGallery extends StatelessWidget {
  const MessageIllustrationsGallery({
    super.key,
    required this.illustrations,
    required this.accentColor,
    this.isGenerating = false,
    this.stageText = '',
    this.failedError,
    this.onRetryDirect,
    this.onEditPromptRetry,
    this.onDismissError,
    this.onRegenerateWithPrompt,
    this.onUseAsBackground,
    this.onDeleteIllustration,
  });

  final List<MessageIllustrationItem> illustrations;
  final Color accentColor;
  final bool isGenerating;
  final String stageText;
  final String? failedError;
  final VoidCallback? onRetryDirect;
  final VoidCallback? onEditPromptRetry;
  final VoidCallback? onDismissError;
  final ValueChanged<MessageIllustrationItem>? onRegenerateWithPrompt;
  final ValueChanged<String>? onUseAsBackground;
  final ValueChanged<MessageIllustrationItem>? onDeleteIllustration;

  void _openLightbox(BuildContext context, MessageIllustrationItem item) {
    unawaited(
      showIllustrationLightbox(
        context,
        item: item,
        accentColor: accentColor,
        onRegenerateWithPrompt: onRegenerateWithPrompt,
        onUseAsBackground: onUseAsBackground,
        onDeleteIllustration: onDeleteIllustration,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cleanError = (failedError ?? '').trim();
    final showFailureCard = !isGenerating && cleanError.isNotEmpty;
    if (illustrations.isEmpty && !isGenerating && !showFailureCard) {
      return const SizedBox.shrink();
    }
    final tokens = context.tavernTokens;
    final cleanStage = stageText.trim();
    final warnAccent =
        tokens.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (illustrations.isNotEmpty)
            LayoutBuilder(
              builder: (ctx, box) {
                final maxW =
                    box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 340.0;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: illustrations.map((item) {
                    final fullUrl = resolveIllustrationUrl(item.url);
                    final isLandscape = item.size.startsWith('1216') ||
                        item.size.startsWith('1344') ||
                        item.size.startsWith('1536') ||
                        item.size.startsWith('1792');
                    final w = (isLandscape ? 320.0 : 220.0).clamp(160.0, maxW);
                    final h = isLandscape ? (w * 0.62) : (w * 1.28);
                    return GestureDetector(
                      key: Key('msg_illustration_card_${item.id}'),
                      onTap: () => _openLightbox(context, item),
                      child: Container(
                        width: w,
                        height: h,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: accentColor.withValues(alpha: 0.42),
                            width: 1.2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: accentColor.withValues(alpha: 0.16),
                              blurRadius: 14,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            TavernPortraitImage(
                              source: fullUrl,
                              fit: BoxFit.cover,
                              enableVideo: false,
                              enableAnimation: false,
                            ),
                            Positioned(
                              left: 8,
                              right: 8,
                              bottom: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.56),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.auto_awesome_rounded,
                                      size: 12,
                                      color: Colors.white,
                                    ),
                                    SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        '剧情插画 · 点击查看大图与提示词',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.8,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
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
                  }).toList(),
                );
              },
            ),
          if (isGenerating)
            Container(
              key: const Key('msg_illustration_loading_card'),
              margin: EdgeInsets.only(top: illustrations.isNotEmpty ? 8 : 0),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: tokens.isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: accentColor.withValues(alpha: 0.35)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accentColor,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Flexible(
                    child: Text(
                      cleanStage.isNotEmpty
                          ? '🎨 $cleanStage'
                          : '🎨 正在根据剧情写词并绘制插画 CG…',
                      style: TextStyle(
                        fontSize: 12.4,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (showFailureCard)
            Container(
              key: const Key('msg_illustration_failed_card'),
              margin: EdgeInsets.only(top: illustrations.isNotEmpty ? 8 : 0),
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              decoration: BoxDecoration(
                color: warnAccent.withValues(alpha: tokens.isDark ? 0.14 : 0.10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: warnAccent.withValues(alpha: tokens.isDark ? 0.42 : 0.38),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: warnAccent,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '剧情插画未能生成',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      if (onDismissError != null)
                        InkWell(
                          key: const Key('msg_illustration_dismiss_error_btn'),
                          onTap: onDismissError,
                          borderRadius: BorderRadius.circular(999),
                          child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    cleanError,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.6,
                      height: 1.4,
                      color: tokens.secondaryText,
                    ),
                  ),
                  if (onRetryDirect != null || onEditPromptRetry != null) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (onRetryDirect != null)
                          Material(
                            color: accentColor.withValues(
                              alpha: tokens.isDark ? 0.24 : 0.14,
                            ),
                            shape: StadiumBorder(
                              side: BorderSide(
                                color: accentColor.withValues(alpha: 0.55),
                                width: 0.9,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: const Key('msg_illustration_retry_btn'),
                              onTap: onRetryDirect,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.refresh_rounded,
                                      size: 13.5,
                                      color: accentColor,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '一键重试',
                                      style: TextStyle(
                                        fontSize: 11.6,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (onEditPromptRetry != null)
                          Material(
                            color: tokens.surfaceElevated.withValues(
                              alpha: tokens.isDark ? 0.55 : 0.78,
                            ),
                            shape: StadiumBorder(
                              side: BorderSide(
                                color: tokens.glassBorder,
                                width: 0.9,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: const Key('msg_illustration_edit_retry_btn'),
                              onTap: onEditPromptRetry,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.tune_rounded,
                                      size: 13.5,
                                      color: tokens.secondaryText,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '改词 / 换模型',
                                      style: TextStyle(
                                        fontSize: 11.6,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
