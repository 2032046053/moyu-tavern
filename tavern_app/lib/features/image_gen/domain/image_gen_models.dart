import 'package:flutter/foundation.dart';

/// 挂载在单条聊天消息下的剧情插画 CG 条目
@immutable
class MessageIllustrationItem {
  const MessageIllustrationItem({
    required this.id,
    required this.url,
    required this.prompt,
    this.negativePrompt = '',
    this.model = '',
    this.provider = 'openai',
    this.size = '832x1216',
    this.cost = 0.0,
    this.promptSource = 'manual',
    this.referencePortraitUrl = '',
    this.createdAt = '',
  });

  final String id;
  final String url;
  final String prompt;
  final String negativePrompt;
  final String model;
  final String provider;
  final String size;
  final double cost;
  final String promptSource;
  final String referencePortraitUrl;
  final String createdAt;

  factory MessageIllustrationItem.fromJson(Map<String, dynamic> json) {
    return MessageIllustrationItem(
      id: (json['id'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      prompt: (json['prompt'] ?? '').toString(),
      negativePrompt: (json['negativePrompt'] ?? '').toString(),
      model: (json['model'] ?? '').toString(),
      provider: (json['provider'] ?? 'openai').toString(),
      size: (json['size'] ?? '832x1216').toString(),
      cost: (json['cost'] as num?)?.toDouble() ?? 0.0,
      promptSource: (json['promptSource'] ?? 'manual').toString(),
      referencePortraitUrl: (json['referencePortraitUrl'] ?? '').toString(),
      createdAt: (json['createdAt'] ?? '').toString(),
    );
  }
}

/// 管理员后台配置的官方按张计费生图模型
@immutable
class OfficialImageModelItem {
  const OfficialImageModelItem({
    required this.id,
    required this.displayName,
    required this.provider,
    required this.modelName,
    required this.defaultSize,
    required this.pricePerImage,
    this.sortOrder = 100,
  });

  final String id;
  final String displayName;
  final String provider;
  final String modelName;
  final String defaultSize;
  final double pricePerImage;
  final int sortOrder;

  factory OfficialImageModelItem.fromJson(Map<String, dynamic> json) {
    return OfficialImageModelItem(
      id: (json['id'] ?? '').toString(),
      displayName: (json['displayName'] ?? '').toString(),
      provider: (json['provider'] ?? 'openai').toString(),
      modelName: (json['modelName'] ?? '').toString(),
      defaultSize: (json['defaultSize'] ?? '832x1216').toString(),
      pricePerImage: (json['pricePerImage'] as num?)?.toDouble() ?? 0.0,
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 100,
    );
  }
}

/// 画风预设（自动填充画风正面词与防崩负面词）
@immutable
class ImageStylePresetItem {
  const ImageStylePresetItem({
    required this.id,
    required this.label,
    required this.prefix,
    required this.negative,
  });

  final String id;
  final String label;
  final String prefix;
  final String negative;

  factory ImageStylePresetItem.fromJson(Map<String, dynamic> json) {
    return ImageStylePresetItem(
      id: (json['id'] ?? 'anime').toString(),
      label: (json['label'] ?? '高定二次元 CG').toString(),
      prefix: (json['prefix'] ?? '').toString(),
      negative: (json['negative'] ?? '').toString(),
    );
  }
}

/// 从用户/官方上游 API 直接查询到的可用生图或写词模型条目
@immutable
class ImageGenModelOption {
  const ImageGenModelOption({
    required this.id,
    this.label = '',
    this.recommended = false,
    this.suggestedProvider = 'openai',
  });

  final String id;
  final String label;
  final bool recommended;
  final String suggestedProvider;

  String get displayLabel => label.trim().isNotEmpty ? label.trim() : id;

  factory ImageGenModelOption.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim();
    return ImageGenModelOption(
      id: id,
      label: (json['label'] ?? id).toString(),
      recommended: json['recommended'] == true,
      suggestedProvider: (json['suggestedProvider'] ?? 'openai').toString(),
    );
  }
}

/// 第 1 阶段写词草稿返回
@immutable
class ImagePromptDraftResult {
  const ImagePromptDraftResult({
    required this.prompt,
    required this.negativePrompt,
    required this.appearanceTag,
    required this.stylePreset,
    required this.source,
    this.referencePortraitUrl = '',
  });

  final String prompt;
  final String negativePrompt;
  final String appearanceTag;
  final String stylePreset;
  final String source;
  final String referencePortraitUrl;

  factory ImagePromptDraftResult.fromJson(Map<String, dynamic> json) {
    return ImagePromptDraftResult(
      prompt: (json['prompt'] ?? '').toString(),
      negativePrompt: (json['negativePrompt'] ?? '').toString(),
      appearanceTag: (json['appearanceTag'] ?? '').toString(),
      stylePreset: (json['stylePreset'] ?? 'anime').toString(),
      source: (json['source'] ?? 'fallback').toString(),
      referencePortraitUrl: (json['referencePortraitUrl'] ?? '').toString(),
    );
  }
}

/// 用户生图与写词模块完整配置
@immutable
class ImageGenConfigModel {
  const ImageGenConfigModel({
    this.channelMode = 'official',
    this.officialImageModelId = '',
    this.customProvider = 'openai',
    this.customBaseUrl = '',
    this.hasCustomApiKey = false,
    this.customApiKeyMask = '',
    this.customModel = '',
    this.size = '832x1216',
    this.stylePreset = 'anime',
    this.stylePrefix = '',
    this.negativePrompt = '',
    this.promptFormat = 'natural',
    this.promptWriterMode = 'separate',
    this.promptWriterSystemPrompt = '',
    this.promptWriterChannel = 'follow_chat',
    this.writerBaseUrl = '',
    this.hasWriterApiKey = false,
    this.writerApiKeyMask = '',
    this.writerModel = '',
    this.autoGenerate = false,
    this.confirmBeforeGenerate = true,
    this.usePortraitReference = true,
    this.allowNsfwPrompt = true,
    this.sdSteps = 24,
    this.sdCfgScale = 7.0,
    this.characterAppearances = const <String, String>{},
  });

  final String channelMode; // official | custom
  final String officialImageModelId;
  final String customProvider; // openai | chat_image | sd_webui
  final String customBaseUrl;
  final bool hasCustomApiKey;
  final String customApiKeyMask;
  final String customModel;
  final String size;
  final String stylePreset;
  final String stylePrefix;
  final String negativePrompt;
  final String promptFormat; // natural | tags
  final String promptWriterMode; // separate | inline_tag
  final String promptWriterSystemPrompt;
  final String promptWriterChannel; // follow_chat | custom
  final String writerBaseUrl;
  final bool hasWriterApiKey;
  final String writerApiKeyMask;
  final String writerModel;
  final bool autoGenerate;
  final bool confirmBeforeGenerate;
  final bool usePortraitReference;
  final bool allowNsfwPrompt;
  final int sdSteps;
  final double sdCfgScale;
  final Map<String, String> characterAppearances;

  factory ImageGenConfigModel.fromJson(Map<String, dynamic> json) {
    final rawApps = json['characterAppearances'];
    final apps = <String, String>{};
    if (rawApps is Map) {
      rawApps.forEach((k, v) {
        final key = k.toString().trim();
        final val = (v ?? '').toString().trim();
        if (key.isNotEmpty && val.isNotEmpty) {
          apps[key] = val;
        }
      });
    }
    return ImageGenConfigModel(
      channelMode: (json['channelMode'] ?? 'official').toString(),
      officialImageModelId: (json['officialImageModelId'] ?? '').toString(),
      customProvider: (json['customProvider'] ?? 'openai').toString(),
      customBaseUrl: (json['customBaseUrl'] ?? '').toString(),
      hasCustomApiKey: json['hasCustomApiKey'] == true,
      customApiKeyMask: (json['customApiKeyMask'] ?? '').toString(),
      customModel: (json['customModel'] ?? '').toString(),
      size: (json['size'] ?? '832x1216').toString(),
      stylePreset: (json['stylePreset'] ?? 'anime').toString(),
      stylePrefix: (json['stylePrefix'] ?? '').toString(),
      negativePrompt: (json['negativePrompt'] ?? '').toString(),
      promptFormat: (json['promptFormat'] ?? 'natural').toString(),
      promptWriterMode: (json['promptWriterMode'] ?? 'separate').toString(),
      promptWriterSystemPrompt:
          (json['promptWriterSystemPrompt'] ?? '').toString(),
      promptWriterChannel:
          (json['promptWriterChannel'] ?? 'follow_chat').toString(),
      writerBaseUrl: (json['writerBaseUrl'] ?? '').toString(),
      hasWriterApiKey: json['hasWriterApiKey'] == true,
      writerApiKeyMask: (json['writerApiKeyMask'] ?? '').toString(),
      writerModel: (json['writerModel'] ?? '').toString(),
      autoGenerate: json['autoGenerate'] == true,
      confirmBeforeGenerate: json['confirmBeforeGenerate'] != false,
      usePortraitReference: json['usePortraitReference'] != false,
      allowNsfwPrompt: json['allowNsfwPrompt'] != false,
      sdSteps: (json['sdSteps'] as num?)?.toInt() ?? 24,
      sdCfgScale: (json['sdCfgScale'] as num?)?.toDouble() ?? 7.0,
      characterAppearances: apps,
    );
  }

  ImageGenConfigModel copyWith({
    String? channelMode,
    String? officialImageModelId,
    String? customProvider,
    String? customBaseUrl,
    bool? hasCustomApiKey,
    String? customApiKeyMask,
    String? customModel,
    String? size,
    String? stylePreset,
    String? stylePrefix,
    String? negativePrompt,
    String? promptFormat,
    String? promptWriterMode,
    String? promptWriterSystemPrompt,
    String? promptWriterChannel,
    String? writerBaseUrl,
    bool? hasWriterApiKey,
    String? writerApiKeyMask,
    String? writerModel,
    bool? autoGenerate,
    bool? confirmBeforeGenerate,
    bool? usePortraitReference,
    bool? allowNsfwPrompt,
    int? sdSteps,
    double? sdCfgScale,
    Map<String, String>? characterAppearances,
  }) {
    return ImageGenConfigModel(
      channelMode: channelMode ?? this.channelMode,
      officialImageModelId: officialImageModelId ?? this.officialImageModelId,
      customProvider: customProvider ?? this.customProvider,
      customBaseUrl: customBaseUrl ?? this.customBaseUrl,
      hasCustomApiKey: hasCustomApiKey ?? this.hasCustomApiKey,
      customApiKeyMask: customApiKeyMask ?? this.customApiKeyMask,
      customModel: customModel ?? this.customModel,
      size: size ?? this.size,
      stylePreset: stylePreset ?? this.stylePreset,
      stylePrefix: stylePrefix ?? this.stylePrefix,
      negativePrompt: negativePrompt ?? this.negativePrompt,
      promptFormat: promptFormat ?? this.promptFormat,
      promptWriterMode: promptWriterMode ?? this.promptWriterMode,
      promptWriterSystemPrompt:
          promptWriterSystemPrompt ?? this.promptWriterSystemPrompt,
      promptWriterChannel: promptWriterChannel ?? this.promptWriterChannel,
      writerBaseUrl: writerBaseUrl ?? this.writerBaseUrl,
      hasWriterApiKey: hasWriterApiKey ?? this.hasWriterApiKey,
      writerApiKeyMask: writerApiKeyMask ?? this.writerApiKeyMask,
      writerModel: writerModel ?? this.writerModel,
      autoGenerate: autoGenerate ?? this.autoGenerate,
      confirmBeforeGenerate:
          confirmBeforeGenerate ?? this.confirmBeforeGenerate,
      usePortraitReference: usePortraitReference ?? this.usePortraitReference,
      allowNsfwPrompt: allowNsfwPrompt ?? this.allowNsfwPrompt,
      sdSteps: sdSteps ?? this.sdSteps,
      sdCfgScale: sdCfgScale ?? this.sdCfgScale,
      characterAppearances: characterAppearances ?? this.characterAppearances,
    );
  }
}
