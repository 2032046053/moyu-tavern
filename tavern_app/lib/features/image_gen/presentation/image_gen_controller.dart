import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/tavern_api_client.dart';
import '../../characters/domain/character.dart';
import '../../characters/domain/portrait_media.dart';
import '../domain/image_gen_models.dart';

/// 从角色专属自定义背景/立绘配置中提取可作为生图参考的图片 URL（视频/Live2D 自动取 posterUrl）
String resolvePerCharacterBackgroundImageUrl(
  String? bgUrl,
  Map<String, dynamic>? bgMeta,
) {
  final rawBg = (bgUrl ?? '').trim();
  if (rawBg.isEmpty) return '';
  if (isRenderableImageUrl(rawBg)) {
    return resolveTavernMediaUrl(rawBg);
  }
  if (bgMeta != null) {
    for (final key in const ['posterUrl', 'widePosterUrl', 'mediaUrl']) {
      final cand = (bgMeta[key] ?? '').toString().trim();
      if (isRenderableImageUrl(cand)) {
        return resolveTavernMediaUrl(cand);
      }
    }
  }
  return '';
}

/// 解析角色当前在界面上实际生效的生图参考立绘 URL：
/// - 自定义角色：优先取最新更换后的 character.avatarPortraitSource（即最新上传/绑定的立绘，绝不退回初始旧图），若为无封面视频则回退角色专属背景图；
/// - 官方角色：因「换动态立绘」写入角色专属背景，若用户配置了角色专属图则优先参考该新图，否则回退官方默认立绘封面。
String resolveActivePortraitReferenceUrl(
  CharacterCardModel character, {
  String? perCharacterBackgroundUrl,
  Map<String, dynamic>? perCharacterBackgroundMeta,
}) {
  final customBgImg = resolvePerCharacterBackgroundImageUrl(
    perCharacterBackgroundUrl,
    perCharacterBackgroundMeta,
  );
  final charPortraitImg = (character.avatarPortraitSource ?? '').trim();
  if (!character.isCustom && customBgImg.isNotEmpty) {
    return customBgImg;
  }
  if (charPortraitImg.isNotEmpty && isRenderableImageUrl(charPortraitImg)) {
    return resolveTavernMediaUrl(charPortraitImg);
  }
  final rawPortrait = (character.portraitAssetOrUrl ?? '').trim();
  if (rawPortrait.isNotEmpty && isRenderableImageUrl(rawPortrait)) {
    return resolveTavernMediaUrl(rawPortrait);
  }
  return customBgImg;
}

final _detailsBlockRe = RegExp(
  r'<details\b[^>]*>[\s\S]*?</details\s*>',
  caseSensitive: false,
);
final _thinkBlockRe = RegExp(
  r'<(?:think|thinking|thought|reasoning|cot|scratchpad|reflection|analysis)\b[^>]*>[\s\S]*?</(?:think|thinking|thought|reasoning|cot|scratchpad|reflection|analysis)\s*>',
  caseSensitive: false,
);
final _presetMetaBlockRe = RegExp(
  r'<([A-Za-z0-9_~-]*?(?:tucao|planning|plan|plot_guidance|advice|options|choices|moyu_choices|summary_format|summary|archive_log|archive|status_bar|moyu_status|status|memory|img_prompt|ooc|system|meta|style|script|dice|roll|calc|calculation|judge|judgment|verdict|variable|rng|seed)[A-Za-z0-9_~-]*)(?:\s[^>]*)?>[\s\S]*?</\1\s*>',
  caseSensitive: false,
);
final _presetUnclosedTailRe = RegExp(
  r'<(?:details|think|thinking|thought|reasoning|cot|scratchpad|status|status_bar|moyu_status|img_prompt|moyu_choices|options|choices|summary_format|archive_log|tucao|dice_calculation|dice|calculation|[A-Za-z0-9_~-]*(?:planning|calculation|variable)[A-Za-z0-9_~-]*)(?:\s[^>]*)?>[\s\S]*$',
  caseSensitive: false,
);
final _fencedMetaBlockRe = RegExp(
  r'```(?:status|json|yaml|yml|xml|html|thinking|thought|plan|summary|archive)\b[\s\S]*?```',
  caseSensitive: false,
);
final _htmlCommentRe = RegExp(r'<!--[\s\S]*?-->');
final _oocInlineRe = RegExp(
  r'(?:\(\(\s*OOC[\s\S]*?\)\)|（（\s*OOC[\s\S]*?））)',
  caseSensitive: false,
);
final _htmlTagRe = RegExp(r'</?[A-Za-z][A-Za-z0-9_~:-]*(?:\s[^>\n]{0,160})?>');

/// 清洗送往生图写词模块的剧情正文：
/// 彻底剥离预设思维链（<details>/<think>/<tucao>/<konatan_planning~> 等）、选项、摘要、状态栏、OOC 与 HTML 标签，
/// 仅保留纯净可视化剧情文本并安全限长，避免超长 422 报错与画风污染。
String sanitizeSceneTextForImagePrompt(String raw, {int maxChars = 2000}) {
  var text = raw.trim();
  if (text.isEmpty) return '';
  for (var i = 0; i < 4; i++) {
    final next = text.replaceAll(_detailsBlockRe, '\n');
    if (next == text) break;
    text = next;
  }
  text = text.replaceAll(_thinkBlockRe, '\n');
  for (var i = 0; i < 3; i++) {
    final next = text.replaceAll(_presetMetaBlockRe, '\n');
    if (next == text) break;
    text = next;
  }
  text = text.replaceAll(_fencedMetaBlockRe, '\n');
  text = text.replaceAll(_htmlCommentRe, '');
  text = text.replaceAll(_oocInlineRe, '');
  text = text.replaceAll(_presetUnclosedTailRe, '');
  text = text.replaceAll(_htmlTagRe, '');
  text = text.replaceAll(RegExp(r'[ \t]+\n'), '\n');
  text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  if (maxChars > 0 && text.length > maxChars) {
    if (maxChars >= 400) {
      final headLen = maxChars ~/ 3;
      final tailLen = maxChars - headLen - 5;
      text =
          '${text.substring(0, headLen).trimRight()}\n...\n${text.substring(text.length - tailLen).trimLeft()}';
    } else {
      text = text.substring(text.length - maxChars).trimLeft();
    }
  }
  return text.trim();
}

@immutable
class ImageGenFailureInfo {
  const ImageGenFailureInfo({
    required this.message,
    this.prompt = '',
    this.negativePrompt = '',
  });

  final String message;
  final String prompt;
  final String negativePrompt;
}

@immutable
class ImageGenState {
  const ImageGenState({
    this.loaded = false,
    this.loading = false,
    this.saving = false,
    this.config = const ImageGenConfigModel(),
    this.officialModels = const <OfficialImageModelItem>[],
    this.stylePresets = const <ImageStylePresetItem>[
      ImageStylePresetItem(
        id: 'anime',
        label: '高定二次元 CG',
        prefix:
            'masterpiece, best quality, exquisite anime visual novel CG illustration, delicate cel shading, luminous eyes, cinematic lighting',
        negative:
            'lowres, bad anatomy, bad hands, extra fingers, blurry, watermark, text, signature, worst quality',
      ),
      ImageStylePresetItem(
        id: 'cinematic',
        label: '电影光影厚涂',
        prefix:
            'masterpiece, semi-realistic anime painterly illustration, dramatic chiaroscuro volumetric lighting, shallow depth of field',
        negative:
            'lowres, flat lighting, bad proportions, extra limbs, text, watermark, blurry',
      ),
      ImageStylePresetItem(
        id: 'watercolor',
        label: '清透水彩绘本',
        prefix:
            'masterpiece, soft dreamy anime watercolor illustration, pastel palette, translucent light petals, delicate ink lineart',
        negative: 'harsh shadows, dark muddy colors, lowres, text, watermark, blurry',
      ),
      ImageStylePresetItem(
        id: 'cyber',
        label: '赛博霓虹夜色',
        prefix:
            'masterpiece, vibrant anime cyberpunk night illustration, neon rain reflections, glowing rim light, rich bokeh',
        negative: 'lowres, daytime, washed out, bad hands, text, watermark, blurry',
      ),
      ImageStylePresetItem(
        id: 'oil',
        label: '古典油画绮梦',
        prefix:
            'masterpiece, ornate gothic anime oil painting style, gilded candlelight, Baroque rich texture, expressive brushwork',
        negative: 'modern UI, flat vector, lowres, bad anatomy, text, watermark',
      ),
      ImageStylePresetItem(
        id: 'custom',
        label: '完全自定义',
        prefix: '',
        negative: 'lowres, bad anatomy, watermark, text, blurry',
      ),
    ],
    this.defaultNaturalPrompt = '',
    this.defaultTagsPrompt = '',
    this.walletBalance = 0.0,
    this.generatingMessageIds = const <String>{},
    this.generatingStageByMessageId = const <String, String>{},
    this.failedAttemptByMessageId = const <String, ImageGenFailureInfo>{},
  });

  final bool loaded;
  final bool loading;
  final bool saving;
  final ImageGenConfigModel config;
  final List<OfficialImageModelItem> officialModels;
  final List<ImageStylePresetItem> stylePresets;
  final String defaultNaturalPrompt;
  final String defaultTagsPrompt;
  final double walletBalance;
  final Set<String> generatingMessageIds;
  final Map<String, String> generatingStageByMessageId;
  final Map<String, ImageGenFailureInfo> failedAttemptByMessageId;

  bool isGeneratingForMessage(String messageId) =>
      generatingMessageIds.contains(messageId);

  String stageTextForMessage(String messageId) =>
      generatingStageByMessageId[messageId] ?? '';

  ImageGenFailureInfo? failureForMessage(String messageId) =>
      failedAttemptByMessageId[messageId];

  String? errorForMessage(String messageId) =>
      failedAttemptByMessageId[messageId]?.message;

  OfficialImageModelItem? get activeOfficialModel {
    if (officialModels.isEmpty) return null;
    if (config.officialImageModelId.isNotEmpty) {
      for (final m in officialModels) {
        if (m.id == config.officialImageModelId) return m;
      }
    }
    return officialModels.first;
  }

  ImageGenState copyWith({
    bool? loaded,
    bool? loading,
    bool? saving,
    ImageGenConfigModel? config,
    List<OfficialImageModelItem>? officialModels,
    List<ImageStylePresetItem>? stylePresets,
    String? defaultNaturalPrompt,
    String? defaultTagsPrompt,
    double? walletBalance,
    Set<String>? generatingMessageIds,
    Map<String, String>? generatingStageByMessageId,
    Map<String, ImageGenFailureInfo>? failedAttemptByMessageId,
  }) {
    return ImageGenState(
      loaded: loaded ?? this.loaded,
      loading: loading ?? this.loading,
      saving: saving ?? this.saving,
      config: config ?? this.config,
      officialModels: officialModels ?? this.officialModels,
      stylePresets: stylePresets ?? this.stylePresets,
      defaultNaturalPrompt: defaultNaturalPrompt ?? this.defaultNaturalPrompt,
      defaultTagsPrompt: defaultTagsPrompt ?? this.defaultTagsPrompt,
      walletBalance: walletBalance ?? this.walletBalance,
      generatingMessageIds: generatingMessageIds ?? this.generatingMessageIds,
      generatingStageByMessageId:
          generatingStageByMessageId ?? this.generatingStageByMessageId,
      failedAttemptByMessageId:
          failedAttemptByMessageId ?? this.failedAttemptByMessageId,
    );
  }
}

class ImageGenController extends StateNotifier<ImageGenState> {
  ImageGenController() : super(const ImageGenState());

  Future<void> refreshConfig({String characterId = ''}) async {
    if (!TavernApiClient.instance.hasToken) return;
    state = state.copyWith(loading: true);
    try {
      final query = characterId.trim().isNotEmpty
          ? '?characterId=${Uri.encodeQueryComponent(characterId.trim())}'
          : '';
      final res =
          await TavernApiClient.instance.getJson('/api/image-gen/config$query');
      final cfgMap = res['config'] is Map
          ? Map<String, dynamic>.from(res['config'] as Map)
          : <String, dynamic>{};
      var cfg = ImageGenConfigModel.fromJson(cfgMap);
      final charApp = (res['characterAppearancePrompt'] ?? '').toString().trim();
      if (characterId.trim().isNotEmpty && charApp.isNotEmpty) {
        final nextApps = Map<String, String>.from(cfg.characterAppearances)
          ..[characterId.trim()] = charApp;
        cfg = cfg.copyWith(characterAppearances: nextApps);
      }

      final rawModels = res['officialModels'];
      final officialModels = rawModels is List
          ? rawModels
              .whereType<Map>()
              .map(
                (e) =>
                    OfficialImageModelItem.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : state.officialModels;

      final rawPresets = res['stylePresets'];
      final presets = rawPresets is List && rawPresets.isNotEmpty
          ? rawPresets
              .whereType<Map>()
              .map(
                (e) =>
                    ImageStylePresetItem.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : state.stylePresets;

      final defaults = res['defaultWriterPrompts'] is Map
          ? Map<String, dynamic>.from(res['defaultWriterPrompts'] as Map)
          : const <String, dynamic>{};

      state = state.copyWith(
        loaded: true,
        loading: false,
        config: cfg,
        officialModels: officialModels,
        stylePresets: presets,
        defaultNaturalPrompt:
            (defaults['natural'] ?? state.defaultNaturalPrompt).toString(),
        defaultTagsPrompt:
            (defaults['tags'] ?? state.defaultTagsPrompt).toString(),
        walletBalance:
            (res['walletBalance'] as num?)?.toDouble() ?? state.walletBalance,
      );
    } catch (_) {
      state = state.copyWith(loading: false);
    }
  }

  Future<bool> saveConfig(Map<String, dynamic> patch) async {
    if (!TavernApiClient.instance.hasToken) {
      // 离线/测试环境本地同步更新
      final merged = <String, dynamic>{
        'channelMode': state.config.channelMode,
        'officialImageModelId': state.config.officialImageModelId,
        'customProvider': state.config.customProvider,
        'customBaseUrl': state.config.customBaseUrl,
        'hasCustomApiKey': state.config.hasCustomApiKey,
        'customApiKeyMask': state.config.customApiKeyMask,
        'customModel': state.config.customModel,
        'size': state.config.size,
        'stylePreset': state.config.stylePreset,
        'stylePrefix': state.config.stylePrefix,
        'negativePrompt': state.config.negativePrompt,
        'promptFormat': state.config.promptFormat,
        'promptWriterMode': state.config.promptWriterMode,
        'promptWriterSystemPrompt': state.config.promptWriterSystemPrompt,
        'promptWriterChannel': state.config.promptWriterChannel,
        'writerBaseUrl': state.config.writerBaseUrl,
        'hasWriterApiKey': state.config.hasWriterApiKey,
        'writerApiKeyMask': state.config.writerApiKeyMask,
        'writerModel': state.config.writerModel,
        'autoGenerate': state.config.autoGenerate,
        'confirmBeforeGenerate': state.config.confirmBeforeGenerate,
        'usePortraitReference': state.config.usePortraitReference,
        'allowNsfwPrompt': state.config.allowNsfwPrompt,
        'sdSteps': state.config.sdSteps,
        'sdCfgScale': state.config.sdCfgScale,
        'characterAppearances': state.config.characterAppearances,
        ...patch,
      };
      state = state.copyWith(
        loaded: true,
        config: ImageGenConfigModel.fromJson(merged),
      );
      return true;
    }

    state = state.copyWith(saving: true);
    try {
      final res =
          await TavernApiClient.instance.putJson('/api/image-gen/config', patch);
      final cfgMap = res['config'] is Map
          ? Map<String, dynamic>.from(res['config'] as Map)
          : <String, dynamic>{};
      state = state.copyWith(
        loaded: true,
        saving: false,
        config: ImageGenConfigModel.fromJson(cfgMap),
      );
      return true;
    } catch (_) {
      state = state.copyWith(saving: false);
      rethrow;
    }
  }

  Future<void> saveCharacterAppearance(
    String characterId,
    String appearancePrompt,
  ) async {
    final cid = characterId.trim();
    if (cid.isEmpty) return;
    final clean = appearancePrompt.trim();
    final nextApps = Map<String, String>.from(state.config.characterAppearances);
    if (clean.isEmpty) {
      nextApps.remove(cid);
    } else {
      nextApps[cid] = clean;
    }
    state = state.copyWith(
      config: state.config.copyWith(characterAppearances: nextApps),
    );
    if (!TavernApiClient.instance.hasToken) return;
    await TavernApiClient.instance.putJson(
      '/api/image-gen/characters/$cid/appearance',
      {'appearancePrompt': clean},
    );
  }

  Future<({List<ImageGenModelOption> models, String baseUrl, String notice, String? error})>
      queryModels({
    required String target,
    required String provider,
    required String baseUrl,
    String apiKey = '',
  }) async {
    final cleanUrl = baseUrl.trim();
    if (cleanUrl.isEmpty) {
      return (
        models: const <ImageGenModelOption>[],
        baseUrl: '',
        notice: '',
        error: '请先填写接口地址 (Base URL)',
      );
    }
    if (!TavernApiClient.instance.hasToken) {
      final fallback = target == 'writer'
          ? const <ImageGenModelOption>[
              ImageGenModelOption(id: 'deepseek-chat', recommended: true),
              ImageGenModelOption(id: 'gpt-4o-mini', recommended: true),
              ImageGenModelOption(id: 'gemini-2.5-flash', recommended: true),
            ]
          : (provider == 'sd_webui'
              ? const <ImageGenModelOption>[
                  ImageGenModelOption(
                    id: 'default',
                    label: 'default（跟随 WebUI 当前底模）',
                    recommended: true,
                    suggestedProvider: 'sd_webui',
                  ),
                ]
              : const <ImageGenModelOption>[
                  ImageGenModelOption(
                    id: 'gpt-image-1',
                    recommended: true,
                    suggestedProvider: 'openai',
                  ),
                  ImageGenModelOption(
                    id: 'black-forest-labs/FLUX.1-schnell',
                    recommended: true,
                    suggestedProvider: 'openai',
                  ),
                  ImageGenModelOption(
                    id: 'gemini-2.5-flash-image-preview',
                    recommended: true,
                    suggestedProvider: 'chat_image',
                  ),
                ]);
      return (
        models: fallback,
        baseUrl: cleanUrl,
        notice: '当前为访客预览模式，已展示常用参考模型；登录后可直连该 API 实时读取完整模型清单。',
        error: null,
      );
    }
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/image-gen/models/query',
        {
          'target': target,
          'provider': provider,
          'baseUrl': cleanUrl,
          'apiKey': apiKey.trim(),
        },
        timeout: const Duration(seconds: 35),
      );
      final rawList = res['models'];
      final models = rawList is List
          ? rawList
              .whereType<Map>()
              .map(
                (e) =>
                    ImageGenModelOption.fromJson(Map<String, dynamic>.from(e)),
              )
              .where((e) => e.id.isNotEmpty)
              .toList()
          : const <ImageGenModelOption>[];
      return (
        models: models,
        baseUrl: (res['baseUrl'] ?? cleanUrl).toString(),
        notice: (res['notice'] ?? '').toString(),
        error: null,
      );
    } catch (e) {
      return (
        models: const <ImageGenModelOption>[],
        baseUrl: cleanUrl,
        notice: '',
        error: e.toString(),
      );
    }
  }

  Future<ImagePromptDraftResult> draftPrompt({
    String chatId = '',
    String messageId = '',
    String characterId = '',
    String sceneText = '',
    String extraInstruction = '',
    String referencePortraitUrl = '',
    bool? usePortraitReference,
    bool forceRedraft = false,
    Map<String, dynamic>? statusData,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      final appearance = state.config.characterAppearances[characterId] ?? '';
      final prefix = state.config.stylePrefix.trim();
      final fallback = [
        if (prefix.isNotEmpty) prefix,
        if (appearance.isNotEmpty) appearance,
        if (extraInstruction.trim().isNotEmpty) extraInstruction.trim(),
        'expressive anime visual novel scene, detailed atmospheric lighting',
      ].join(', ');
      return ImagePromptDraftResult(
        prompt: fallback,
        negativePrompt: state.config.negativePrompt,
        appearanceTag: appearance,
        stylePreset: state.config.stylePreset,
        source: 'local_preview',
        referencePortraitUrl:
            (usePortraitReference ?? state.config.usePortraitReference)
                ? referencePortraitUrl
                : '',
      );
    }
    final cleanScene = sanitizeSceneTextForImagePrompt(sceneText);
    final res = await TavernApiClient.instance.postJson(
      '/api/image-gen/prompt-draft',
      {
        'chatId': chatId,
        'messageId': messageId,
        'characterId': characterId,
        'sceneText': cleanScene,
        'extraInstruction': extraInstruction,
        if (referencePortraitUrl.trim().isNotEmpty)
          'referencePortraitUrl': referencePortraitUrl.trim(),
        if (usePortraitReference != null)
          'usePortraitReference': usePortraitReference,
        if (forceRedraft) 'forceRedraft': true,
        if (statusData != null && statusData.isNotEmpty)
          'statusData': statusData,
      },
      timeout: const Duration(seconds: 60),
    );
    return ImagePromptDraftResult.fromJson(res);
  }

  void _setMessageStage(String messageId, String stageText) {
    if (messageId.isEmpty || !mounted) return;
    final nextStages = Map<String, String>.from(state.generatingStageByMessageId)
      ..[messageId] = stageText;
    state = state.copyWith(generatingStageByMessageId: nextStages);
  }

  void clearFailureForMessage(String messageId) {
    if (messageId.isEmpty ||
        !mounted ||
        !state.failedAttemptByMessageId.containsKey(messageId)) {
      return;
    }
    final nextFailures =
        Map<String, ImageGenFailureInfo>.from(state.failedAttemptByMessageId)
          ..remove(messageId);
    state = state.copyWith(failedAttemptByMessageId: nextFailures);
  }

  @visibleForTesting
  void recordFailureForMessage(
    String messageId, {
    required String message,
    String prompt = '',
    String negativePrompt = '',
  }) {
    if (messageId.isEmpty || !mounted) return;
    final cleanMsg = message.trim().isNotEmpty ? message.trim() : '剧情生图失败，请稍后重试';
    final nextFailures =
        Map<String, ImageGenFailureInfo>.from(state.failedAttemptByMessageId)
          ..[messageId] = ImageGenFailureInfo(
            message: cleanMsg,
            prompt: prompt.trim(),
            negativePrompt: negativePrompt.trim(),
          );
    state = state.copyWith(failedAttemptByMessageId: nextFailures);
  }

  static String _formatFriendlyError(Object err) {
    var msg = err.toString().trim();
    for (final prefix in const ['ApiException: ', 'Exception: ']) {
      if (msg.startsWith(prefix)) {
        msg = msg.substring(prefix.length).trim();
      }
    }
    return msg.isNotEmpty ? msg : '剧情生图失败，请稍后重试';
  }

  static bool _isTransientPollFailure(Object err) {
    if (err is TimeoutException) return true;
    if (err is ApiException) {
      final code = err.statusCode;
      if (code == null) return true;
      return code == 429 || (code >= 500 && code <= 530);
    }
    return true;
  }

  Future<({MessageIllustrationItem illustration, double cost, double balanceAfter})>
      generateIllustration({
    String chatId = '',
    String messageId = '',
    String characterId = '',
    String prompt = '',
    String negativePrompt = '',
    String sceneText = '',
    String extraInstruction = '',
    String size = '',
    String channelMode = '',
    String officialImageModelId = '',
    String referencePortraitUrl = '',
    bool? usePortraitReference,
    Map<String, dynamic>? statusData,
  }) async {
    var lastKnownPrompt = prompt.trim();
    var lastKnownNegative = negativePrompt.trim();

    if (messageId.isNotEmpty) {
      final next = Set<String>.from(state.generatingMessageIds)..add(messageId);
      final nextStages =
          Map<String, String>.from(state.generatingStageByMessageId)
            ..[messageId] = '正在提交生图任务...';
      final nextFailures =
          Map<String, ImageGenFailureInfo>.from(state.failedAttemptByMessageId)
            ..remove(messageId);
      state = state.copyWith(
        generatingMessageIds: next,
        generatingStageByMessageId: nextStages,
        failedAttemptByMessageId: nextFailures,
      );
    }
    try {
      final cleanScene = sanitizeSceneTextForImagePrompt(sceneText);
      final payload = <String, dynamic>{
        'chatId': chatId,
        'messageId': messageId,
        'characterId': characterId,
        'prompt': prompt,
        'negativePrompt': negativePrompt,
        'sceneText': cleanScene,
        'extraInstruction': extraInstruction,
        'size': size,
        'channelMode': channelMode,
        'officialImageModelId': officialImageModelId,
        if (referencePortraitUrl.trim().isNotEmpty)
          'referencePortraitUrl': referencePortraitUrl.trim(),
        if (usePortraitReference != null)
          'usePortraitReference': usePortraitReference,
        if (statusData != null && statusData.isNotEmpty)
          'statusData': statusData,
      };

      Map<String, dynamic>? finalResult;
      try {
        // 优先走异步任务中心（单次请求 <50ms），彻底规避 Cloudflare / Nginx 同步长连接 520/524 超时
        final submitRes = await TavernApiClient.instance.postJson(
          '/api/image-gen/tasks',
          payload,
          timeout: const Duration(seconds: 25),
        );
        final taskId = (submitRes['taskId'] ?? '').toString().trim();
        if (taskId.isEmpty) {
          throw const ApiException('生图任务创建失败，请重试');
        }
        final initialStage = (submitRes['stageText'] ?? '').toString().trim();
        if (initialStage.isNotEmpty) {
          _setMessageStage(messageId, initialStage);
        }

        final deadline = DateTime.now().add(const Duration(seconds: 240));
        var pollIndex = 0;
        var consecutiveTransientErrors = 0;

        while (DateTime.now().isBefore(deadline)) {
          final delayMs = pollIndex < 4 ? 900 : 1500;
          await Future<void>.delayed(Duration(milliseconds: delayMs));
          pollIndex++;

          Map<String, dynamic> taskRes;
          try {
            taskRes = await TavernApiClient.instance.getJson(
              '/api/image-gen/tasks/$taskId?_t=${DateTime.now().millisecondsSinceEpoch}',
            );
            consecutiveTransientErrors = 0;
          } catch (pollErr) {
            if (_isTransientPollFailure(pollErr) &&
                consecutiveTransientErrors < 5) {
              consecutiveTransientErrors++;
              continue;
            }
            rethrow;
          }

          final status = (taskRes['status'] ?? '').toString().trim().toLowerCase();
          final stageText = (taskRes['stageText'] ?? '').toString().trim();
          final taskPrompt = (taskRes['prompt'] ?? '').toString().trim();
          final taskNeg = (taskRes['negativePrompt'] ?? '').toString().trim();
          if (taskPrompt.isNotEmpty) lastKnownPrompt = taskPrompt;
          if (taskNeg.isNotEmpty) lastKnownNegative = taskNeg;
          if (stageText.isNotEmpty) {
            _setMessageStage(messageId, stageText);
          }

          if (status == 'done') {
            finalResult = taskRes;
            break;
          }
          if (status == 'failed') {
            final errMsg = (taskRes['error'] ?? '').toString().trim();
            final code = (taskRes['statusCode'] as num?)?.toInt();
            throw ApiException(
              errMsg.isNotEmpty ? errMsg : '剧情生图失败，请稍后重试',
              statusCode: code,
            );
          }
        }

        if (finalResult == null) {
          throw const ApiException(
            '生图耗时过长（超过 4 分钟），请检查生图接口状态或切换更快的模型后重试',
          );
        }
      } on ApiException catch (e) {
        // 兼容尚未升级异步任务端点的旧版服务端
        if (e.statusCode == 404 || e.statusCode == 405) {
          finalResult = await TavernApiClient.instance.postJson(
            '/api/image-gen/generate',
            payload,
            timeout: const Duration(seconds: 150),
          );
        } else {
          rethrow;
        }
      }

      final rawIll = finalResult['illustration'] is Map
          ? Map<String, dynamic>.from(finalResult['illustration'] as Map)
          : <String, dynamic>{};
      final item = MessageIllustrationItem.fromJson(rawIll);
      final cost = (finalResult['cost'] as num?)?.toDouble() ?? 0.0;
      final balanceAfter =
          (finalResult['balanceAfter'] as num?)?.toDouble() ?? state.walletBalance;
      if (mounted) {
        final nextFailures =
            Map<String, ImageGenFailureInfo>.from(state.failedAttemptByMessageId)
              ..remove(messageId);
        state = state.copyWith(
          walletBalance: balanceAfter,
          failedAttemptByMessageId: nextFailures,
        );
      }
      return (illustration: item, cost: cost, balanceAfter: balanceAfter);
    } catch (e) {
      if (messageId.isNotEmpty && mounted) {
        recordFailureForMessage(
          messageId,
          message: _formatFriendlyError(e),
          prompt: lastKnownPrompt,
          negativePrompt: lastKnownNegative,
        );
      }
      rethrow;
    } finally {
      if (messageId.isNotEmpty && mounted) {
        final next = Set<String>.from(state.generatingMessageIds)
          ..remove(messageId);
        final nextStages =
            Map<String, String>.from(state.generatingStageByMessageId)
              ..remove(messageId);
        state = state.copyWith(
          generatingMessageIds: next,
          generatingStageByMessageId: nextStages,
        );
      }
    }
  }

  Future<List<MessageIllustrationItem>> deleteIllustration({
    required String chatId,
    required String messageId,
    required String illustrationId,
  }) async {
    final res = await TavernApiClient.instance.deleteJson(
      '/api/image-gen/chats/$chatId/messages/$messageId/illustrations/$illustrationId',
    );
    final raw = res['illustrations'];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map(
            (e) =>
                MessageIllustrationItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();
    }
    return const <MessageIllustrationItem>[];
  }
}

final imageGenControllerProvider =
    StateNotifierProvider<ImageGenController, ImageGenState>(
  (ref) => ImageGenController(),
);
