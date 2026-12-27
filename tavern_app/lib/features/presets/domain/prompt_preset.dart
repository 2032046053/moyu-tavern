import 'package:flutter/foundation.dart';

/// 提示词预设采样参数模型（兼容 SillyTavern Chat Completion Preset）
@immutable
class PresetSampling {
  const PresetSampling({
    this.temperature = 0.85,
    this.topP = 0.92,
    this.topK = 0,
    this.minP = 0.0,
    this.frequencyPenalty = 0.0,
    this.presencePenalty = 0.0,
    this.maxTokens = 2048,
    this.squashMidSystem = false,
    this.regexScripts = const [],
    this.thinkingBudget,
    this.thinkingMode,
    this.reasoningEffort,
    this.assistantPrefill,
  });

  final double temperature;
  final double topP;
  final int topK;
  final double minP;
  final double frequencyPenalty;
  final double presencePenalty;
  final int maxTokens;
  final bool squashMidSystem;
  final List<Map<String, dynamic>> regexScripts;
  final int? thinkingBudget;
  final String? thinkingMode;
  final String? reasoningEffort;
  final String? assistantPrefill;

  PresetSampling copyWith({
    double? temperature,
    double? topP,
    int? topK,
    double? minP,
    double? frequencyPenalty,
    double? presencePenalty,
    int? maxTokens,
    bool? squashMidSystem,
    List<Map<String, dynamic>>? regexScripts,
    int? thinkingBudget,
    bool clearThinkingBudget = false,
    String? thinkingMode,
    bool clearThinkingMode = false,
    String? reasoningEffort,
    bool clearReasoningEffort = false,
    String? assistantPrefill,
  }) {
    return PresetSampling(
      temperature: temperature ?? this.temperature,
      topP: topP ?? this.topP,
      topK: topK ?? this.topK,
      minP: minP ?? this.minP,
      frequencyPenalty: frequencyPenalty ?? this.frequencyPenalty,
      presencePenalty: presencePenalty ?? this.presencePenalty,
      maxTokens: maxTokens ?? this.maxTokens,
      squashMidSystem: squashMidSystem ?? this.squashMidSystem,
      regexScripts: regexScripts ?? this.regexScripts,
      thinkingBudget:
          clearThinkingBudget ? null : (thinkingBudget ?? this.thinkingBudget),
      thinkingMode:
          clearThinkingMode ? null : (thinkingMode ?? this.thinkingMode),
      reasoningEffort: clearReasoningEffort
          ? null
          : (reasoningEffort ?? this.reasoningEffort),
      assistantPrefill: assistantPrefill ?? this.assistantPrefill,
    );
  }

  Map<String, dynamic> toJson() => {
        'temperature': temperature,
        'top_p': topP,
        'top_k': topK,
        'min_p': minP,
        'frequency_penalty': frequencyPenalty,
        'presence_penalty': presencePenalty,
        'max_tokens': maxTokens,
        'squash_mid_system': squashMidSystem,
        'regex_scripts': regexScripts,
        if (thinkingBudget != null) 'thinkingBudget': thinkingBudget,
        if (thinkingMode != null && thinkingMode!.isNotEmpty)
          'thinking_mode': thinkingMode,
        if (reasoningEffort != null && reasoningEffort!.isNotEmpty)
          'reasoning_effort': reasoningEffort,
        if (assistantPrefill != null && assistantPrefill!.trim().isNotEmpty)
          'assistant_prefill': assistantPrefill,
      };

  factory PresetSampling.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PresetSampling();
    double d(String k, double def) => (json[k] as num?)?.toDouble() ?? def;
    int i(String k, int def) => (json[k] as num?)?.toInt() ?? def;
    final rawScripts = json['regex_scripts'];
    final scripts = rawScripts is List
        ? rawScripts
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : const <Map<String, dynamic>>[];
    final rawTb = json['thinkingBudget'];
    final tb = rawTb is num ? rawTb.toInt() : null;
    final tm = (json['thinking_mode'] ?? json['thinkingMode'])?.toString().trim();
    final re = (json['reasoning_effort'] ?? json['reasoningEffort'])?.toString().trim();
    final pf = (json['assistant_prefill'] ?? json['assistantPrefill'])?.toString();
    return PresetSampling(
      temperature: d('temperature', 0.85),
      topP: d('top_p', 0.92),
      topK: i('top_k', 0),
      minP: d('min_p', 0.0),
      frequencyPenalty: d('frequency_penalty', 0.0),
      presencePenalty: d('presence_penalty', 0.0),
      maxTokens: i('max_tokens', 2048),
      squashMidSystem: json['squash_mid_system'] == true,
      regexScripts: scripts,
      thinkingBudget: tb,
      thinkingMode: (tm != null && tm.isNotEmpty) ? tm : null,
      reasoningEffort: (re != null && re.isNotEmpty) ? re : null,
      assistantPrefill: (pf != null && pf.trim().isNotEmpty) ? pf : null,
    );
  }
}

@immutable
class PromptEntry {
  const PromptEntry({
    required this.identifier,
    required this.name,
    this.role = 'system',
    this.enabled = true,
    this.isSlot = false,
    this.injectionPosition = 0,
    this.injectionDepth = 0,
    this.content = '',
  });

  final String identifier;
  final String name;
  final String role; // system | user | assistant
  final bool enabled;
  final bool isSlot;
  final int injectionPosition; // 0 = 相对顺序, 1 = 按深度插入对话流
  final int injectionDepth;
  final String content;

  PromptEntry copyWith({
    String? identifier,
    String? name,
    String? role,
    bool? enabled,
    bool? isSlot,
    int? injectionPosition,
    int? injectionDepth,
    String? content,
  }) {
    return PromptEntry(
      identifier: identifier ?? this.identifier,
      name: name ?? this.name,
      role: role ?? this.role,
      enabled: enabled ?? this.enabled,
      isSlot: isSlot ?? this.isSlot,
      injectionPosition: injectionPosition ?? this.injectionPosition,
      injectionDepth: injectionDepth ?? this.injectionDepth,
      content: content ?? this.content,
    );
  }

  Map<String, dynamic> toJson() => {
        'identifier': identifier,
        'name': name,
        'role': role,
        'enabled': enabled,
        'is_slot': isSlot,
        'injection_position': injectionPosition,
        'injection_depth': injectionDepth,
        'content': content,
      };

  factory PromptEntry.fromJson(Map<String, dynamic> json) {
    return PromptEntry(
      identifier: json['identifier']?.toString() ?? 'entry',
      name: json['name']?.toString() ?? '未命名条目',
      role: json['role']?.toString() ?? 'system',
      enabled: json['enabled'] != false,
      isSlot: json['is_slot'] == true,
      injectionPosition: (json['injection_position'] as num?)?.toInt() ?? 0,
      injectionDepth: (json['injection_depth'] as num?)?.toInt() ?? 0,
      content: json['content']?.toString() ?? '',
    );
  }
}

@immutable
class PromptPresetModel {
  const PromptPresetModel({
    required this.id,
    required this.name,
    this.description = '',
    this.isOfficial = false,
    this.sampling = const PresetSampling(),
    this.prompts = const [],
  });

  final String id;
  final String name;
  final String description;
  final bool isOfficial;
  final PresetSampling sampling;
  final List<PromptEntry> prompts;

  PromptPresetModel copyWith({
    String? id,
    String? name,
    String? description,
    bool? isOfficial,
    PresetSampling? sampling,
    List<PromptEntry>? prompts,
  }) {
    return PromptPresetModel(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      isOfficial: isOfficial ?? this.isOfficial,
      sampling: sampling ?? this.sampling,
      prompts: prompts ?? this.prompts,
    );
  }

  factory PromptPresetModel.fromJson(Map<String, dynamic> json) {
    final rawPrompts = json['prompts'] as List<dynamic>? ?? const [];
    return PromptPresetModel(
      id: json['id']?.toString() ?? 'preset_default',
      name: json['name']?.toString() ?? '默认预设',
      description: json['description']?.toString() ?? '',
      isOfficial: json['isOfficial'] == true,
      sampling: PresetSampling.fromJson(
        json['sampling'] as Map<String, dynamic>?,
      ),
      prompts: rawPrompts
          .whereType<Map<String, dynamic>>()
          .map(PromptEntry.fromJson)
          .toList(),
    );
  }

  /// 离线/游客模式本地内置的 3 套默认预设（与服务端保持一致）
  static List<PromptPresetModel> fallbackBuiltins() => const [
        PromptPresetModel(
          id: 'preset_default',
          name: '墨屿通用 · 平衡沉浸',
          description: '默认均衡文风，静态设定前置锁定 KV Cache，动态世界书后置在 Depth=1。',
          isOfficial: true,
          sampling: PresetSampling(temperature: 0.85, topP: 0.92, maxTokens: 2048),
          prompts: [
            PromptEntry(
              identifier: 'main_system',
              name: '主系统指令与排版规范',
              content: '你正在进行沉浸式角色扮演，扮演角色「{{char}}」，与旅人「{{user}}」互动。',
            ),
            PromptEntry(
              identifier: 'char_description',
              name: '角色卡核心设定插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'user_persona',
              name: '旅人人设插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'world_info_before',
              name: '世界书（静态常驻区）',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'chat_history',
              name: '历史对话记录插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'world_info_after',
              name: '世界书（动态按需触发）',
              isSlot: true,
              injectionPosition: 1,
              injectionDepth: 1,
            ),
          ],
        ),
        PromptPresetModel(
          id: 'preset_literary',
          name: '细腻文学 · 电影镜头',
          description: '强化环境光影、微表情与感官描写，慢节奏长文输出。',
          isOfficial: true,
          sampling: PresetSampling(
            temperature: 0.92,
            topP: 0.95,
            presencePenalty: 0.15,
            maxTokens: 3072,
          ),
          prompts: [
            PromptEntry(
              identifier: 'main_system',
              name: '文学叙事核心指令',
              content: '以电影镜头感演绎「{{char}}」，注重细节留白与情绪递进。',
            ),
            PromptEntry(
              identifier: 'char_description',
              name: '角色卡核心设定插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'chat_history',
              name: '历史对话记录插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'post_history_instructions',
              name: '后置文风锚点（Depth 1）',
              injectionPosition: 1,
              injectionDepth: 1,
              content: '[叙事提醒：保持 {{char}} 个人口癖，本轮正文不少于 300 字。]',
            ),
          ],
        ),
        PromptPresetModel(
          id: 'preset_cot',
          name: '深度扮演 · 思维链 CoT',
          description: '先在 <think> 内推演角色动机与情绪暗流，再输出高张力正文。',
          isOfficial: true,
          sampling: PresetSampling(temperature: 0.82, topP: 0.9, maxTokens: 4096),
          prompts: [
            PromptEntry(
              identifier: 'main_system',
              name: '深度扮演主指令',
              content: '完全沉浸为「{{char}}」，绝不跳出角色进行说教。',
            ),
            PromptEntry(
              identifier: 'char_description',
              name: '角色卡核心设定插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'chat_history',
              name: '历史对话记录插槽',
              isSlot: true,
            ),
            PromptEntry(
              identifier: 'cot_instruction',
              name: '隐式思维链推演（CoT）',
              injectionPosition: 1,
              injectionDepth: 0,
              content: '先在 <think>...</think> 中推演角色当下真实动机，再输出正文。',
            ),
          ],
        ),
      ];
}
