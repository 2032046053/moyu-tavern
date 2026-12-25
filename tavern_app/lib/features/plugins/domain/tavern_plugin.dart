import 'package:flutter/foundation.dart';

@immutable
class PluginPromptInjection {
  const PluginPromptInjection({
    required this.id,
    required this.name,
    required this.position,
    required this.role,
    required this.depth,
    required this.content,
    this.enabled = true,
  });

  final String id;
  final String name;
  final String position; // system_prefix | system_suffix | before_last_user | after_last_user | depth
  final String role; // system | user | assistant
  final int depth;
  final String content;
  final bool enabled;

  factory PluginPromptInjection.fromJson(Map<String, dynamic> j) {
    return PluginPromptInjection(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '注入规则').toString(),
      position: (j['position'] ?? 'system_suffix').toString(),
      role: (j['role'] ?? 'system').toString(),
      depth: (j['depth'] as num?)?.toInt() ?? 1,
      content: (j['content'] ?? '').toString(),
      enabled: j['enabled'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'position': position,
        'role': role,
        'depth': depth,
        'content': content,
        'enabled': enabled,
      };

  PluginPromptInjection copyWith({
    String? name,
    String? position,
    String? role,
    int? depth,
    String? content,
    bool? enabled,
  }) {
    return PluginPromptInjection(
      id: id,
      name: name ?? this.name,
      position: position ?? this.position,
      role: role ?? this.role,
      depth: depth ?? this.depth,
      content: content ?? this.content,
      enabled: enabled ?? this.enabled,
    );
  }
}

@immutable
class PluginRegexRule {
  const PluginRegexRule({
    required this.id,
    required this.scriptName,
    required this.findRegex,
    required this.replaceString,
    this.placement = const [2],
    this.disabled = false,
    this.promptOnly = false,
    this.markdownOnly = false,
  });

  final String id;
  final String scriptName;
  final String findRegex;
  final String replaceString;
  final List<int> placement;
  final bool disabled;
  final bool promptOnly;
  final bool markdownOnly;

  factory PluginRegexRule.fromJson(Map<String, dynamic> j) {
    final rawPlaces = j['placement'];
    final places = rawPlaces is List
        ? rawPlaces.map((e) => (e as num?)?.toInt() ?? 2).toList()
        : const <int>[2];
    return PluginRegexRule(
      id: (j['id'] ?? '').toString(),
      scriptName: (j['scriptName'] ?? j['name'] ?? '正则规则').toString(),
      findRegex: (j['findRegex'] ?? '').toString(),
      replaceString: (j['replaceString'] ?? '').toString(),
      placement: places.isEmpty ? const [2] : places,
      disabled: j['disabled'] == true,
      promptOnly: j['promptOnly'] == true,
      markdownOnly: j['markdownOnly'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'scriptName': scriptName,
        'findRegex': findRegex,
        'replaceString': replaceString,
        'placement': placement,
        'disabled': disabled,
        'promptOnly': promptOnly,
        'markdownOnly': markdownOnly,
      };

  PluginRegexRule copyWith({
    String? scriptName,
    String? findRegex,
    String? replaceString,
    bool? disabled,
  }) {
    return PluginRegexRule(
      id: id,
      scriptName: scriptName ?? this.scriptName,
      findRegex: findRegex ?? this.findRegex,
      replaceString: replaceString ?? this.replaceString,
      placement: placement,
      disabled: disabled ?? this.disabled,
      promptOnly: promptOnly,
      markdownOnly: markdownOnly,
    );
  }
}

@immutable
class PluginRequestOverrides {
  const PluginRequestOverrides({
    this.thinkingMode = 'follow',
    this.reasoningEffort = '',
    this.stream,
    this.temperature,
    this.topP,
    this.maxTokens,
  });

  final String thinkingMode; // follow | control | disable
  final String reasoningEffort; // '' | none | minimal | low | medium | high
  final bool? stream;
  final double? temperature;
  final double? topP;
  final int? maxTokens;

  factory PluginRequestOverrides.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const PluginRequestOverrides();
    return PluginRequestOverrides(
      thinkingMode: (j['thinkingMode'] ?? j['thinking_mode'] ?? 'follow').toString(),
      reasoningEffort: (j['reasoningEffort'] ?? j['reasoning_effort'] ?? '').toString(),
      stream: j['stream'] is bool ? j['stream'] as bool : null,
      temperature: (j['temperature'] as num?)?.toDouble(),
      topP: (j['top_p'] as num?)?.toDouble(),
      maxTokens: (j['max_tokens'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'thinkingMode': thinkingMode,
        'reasoningEffort': reasoningEffort,
        'stream': stream,
        'temperature': temperature,
        'top_p': topP,
        'max_tokens': maxTokens,
      };

  PluginRequestOverrides copyWith({
    String? thinkingMode,
    String? reasoningEffort,
    bool? stream,
    bool clearStream = false,
    double? temperature,
    bool clearTemperature = false,
    double? topP,
    int? maxTokens,
    bool clearMaxTokens = false,
  }) {
    return PluginRequestOverrides(
      thinkingMode: thinkingMode ?? this.thinkingMode,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      stream: clearStream ? null : (stream ?? this.stream),
      temperature: clearTemperature ? null : (temperature ?? this.temperature),
      topP: topP ?? this.topP,
      maxTokens: clearMaxTokens ? null : (maxTokens ?? this.maxTokens),
    );
  }
}

@immutable
class PluginSlashCommand {
  const PluginSlashCommand({
    required this.name,
    required this.description,
    required this.template,
    this.pluginId = '',
    this.pluginName = '',
  });

  final String name;
  final String description;
  final String template;
  final String pluginId;
  final String pluginName;

  factory PluginSlashCommand.fromJson(Map<String, dynamic> j) {
    return PluginSlashCommand(
      name: (j['name'] ?? '').toString(),
      description: (j['description'] ?? '插件指令').toString(),
      template: (j['template'] ?? '').toString(),
      pluginId: (j['pluginId'] ?? '').toString(),
      pluginName: (j['pluginName'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'template': template,
      };
}

@immutable
class PluginHooksConfig {
  const PluginHooksConfig({
    this.promptInjections = const [],
    this.regexRules = const [],
    this.requestOverrides = const PluginRequestOverrides(),
    this.macros = const {},
    this.slashCommands = const [],
  });

  final List<PluginPromptInjection> promptInjections;
  final List<PluginRegexRule> regexRules;
  final PluginRequestOverrides requestOverrides;
  final Map<String, String> macros;
  final List<PluginSlashCommand> slashCommands;

  factory PluginHooksConfig.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const PluginHooksConfig();
    final rawInj = j['promptInjections'];
    final rawRx = j['regexRules'];
    final rawMacros = j['macros'];
    final rawCmds = j['slashCommands'];
    return PluginHooksConfig(
      promptInjections: rawInj is List
          ? rawInj
              .whereType<Map<String, dynamic>>()
              .map(PluginPromptInjection.fromJson)
              .toList()
          : const [],
      regexRules: rawRx is List
          ? rawRx
              .whereType<Map<String, dynamic>>()
              .map(PluginRegexRule.fromJson)
              .toList()
          : const [],
      requestOverrides: PluginRequestOverrides.fromJson(
        j['requestOverrides'] is Map<String, dynamic>
            ? j['requestOverrides'] as Map<String, dynamic>
            : null,
      ),
      macros: rawMacros is Map
          ? rawMacros.map((k, v) => MapEntry(k.toString(), v.toString()))
          : const {},
      slashCommands: rawCmds is List
          ? rawCmds
              .whereType<Map<String, dynamic>>()
              .map(PluginSlashCommand.fromJson)
              .toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'promptInjections': promptInjections.map((e) => e.toJson()).toList(),
        'regexRules': regexRules.map((e) => e.toJson()).toList(),
        'requestOverrides': requestOverrides.toJson(),
        'macros': macros,
        'slashCommands': slashCommands.map((e) => e.toJson()).toList(),
      };

  PluginHooksConfig copyWith({
    List<PluginPromptInjection>? promptInjections,
    List<PluginRegexRule>? regexRules,
    PluginRequestOverrides? requestOverrides,
    Map<String, String>? macros,
    List<PluginSlashCommand>? slashCommands,
  }) {
    return PluginHooksConfig(
      promptInjections: promptInjections ?? this.promptInjections,
      regexRules: regexRules ?? this.regexRules,
      requestOverrides: requestOverrides ?? this.requestOverrides,
      macros: macros ?? this.macros,
      slashCommands: slashCommands ?? this.slashCommands,
    );
  }
}

@immutable
class PluginLogEntry {
  const PluginLogEntry({
    required this.ts,
    required this.level,
    required this.stage,
    required this.message,
  });

  final String ts;
  final String level;
  final String stage;
  final String message;

  factory PluginLogEntry.fromJson(Map<String, dynamic> j) {
    return PluginLogEntry(
      ts: (j['ts'] ?? '').toString(),
      level: (j['level'] ?? 'info').toString(),
      stage: (j['stage'] ?? 'runtime').toString(),
      message: (j['message'] ?? '').toString(),
    );
  }
}

@immutable
class TavernPluginModel {
  const TavernPluginModel({
    required this.id,
    required this.slug,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.homePage,
    required this.sourceType,
    required this.sourceUrl,
    required this.runtimeKind,
    required this.entryJs,
    required this.entryCss,
    required this.hasSandboxUi,
    required this.sandboxUrl,
    required this.isEnabled,
    required this.loadOrder,
    required this.hooks,
    required this.settings,
    this.logsCount = 0,
    this.logs = const [],
    this.files = const [],
  });

  final String id;
  final String slug;
  final String name;
  final String version;
  final String author;
  final String description;
  final String homePage;
  final String sourceType; // git_url | zip | json | builtin_template
  final String sourceUrl;
  final String runtimeKind; // sillytavern_js | declarative | hybrid
  final String entryJs;
  final String entryCss;
  final bool hasSandboxUi;
  final String sandboxUrl;
  final bool isEnabled;
  final int loadOrder;
  final PluginHooksConfig hooks;
  final Map<String, dynamic> settings;
  final int logsCount;
  final List<PluginLogEntry> logs;
  final List<String> files;

  String get runtimeLabel {
    switch (runtimeKind) {
      case 'sillytavern_js':
        return 'ST JS 沙盒';
      case 'hybrid':
        return 'ST 混合引擎';
      default:
        return '原生规则引擎';
    }
  }

  factory TavernPluginModel.fromJson(Map<String, dynamic> j) {
    final rawLogs = j['logs'];
    final rawFiles = j['files'];
    return TavernPluginModel(
      id: (j['id'] ?? '').toString(),
      slug: (j['slug'] ?? '').toString(),
      name: (j['name'] ?? '未命名插件').toString(),
      version: (j['version'] ?? '1.0.0').toString(),
      author: (j['author'] ?? '第三方作者').toString(),
      description: (j['description'] ?? '').toString(),
      homePage: (j['homePage'] ?? '').toString(),
      sourceType: (j['sourceType'] ?? 'zip').toString(),
      sourceUrl: (j['sourceUrl'] ?? '').toString(),
      runtimeKind: (j['runtimeType'] ?? 'declarative').toString(),
      entryJs: (j['entryJs'] ?? '').toString(),
      entryCss: (j['entryCss'] ?? '').toString(),
      hasSandboxUi: j['hasSandboxUi'] == true,
      sandboxUrl: (j['sandboxUrl'] ?? '').toString(),
      isEnabled: j['isEnabled'] != false,
      loadOrder: (j['loadOrder'] as num?)?.toInt() ?? 100,
      hooks: PluginHooksConfig.fromJson(
        j['hooks'] is Map<String, dynamic>
            ? j['hooks'] as Map<String, dynamic>
            : null,
      ),
      settings: j['settings'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(j['settings'] as Map<String, dynamic>)
          : const {},
      logsCount: (j['logsCount'] as num?)?.toInt() ??
          (rawLogs is List ? rawLogs.length : 0),
      logs: rawLogs is List
          ? rawLogs
              .whereType<Map<String, dynamic>>()
              .map(PluginLogEntry.fromJson)
              .toList()
          : const [],
      files: rawFiles is List ? rawFiles.map((e) => e.toString()).toList() : const [],
    );
  }

  TavernPluginModel copyWith({
    bool? isEnabled,
    int? loadOrder,
    PluginHooksConfig? hooks,
    Map<String, dynamic>? settings,
    List<PluginLogEntry>? logs,
    int? logsCount,
  }) {
    return TavernPluginModel(
      id: id,
      slug: slug,
      name: name,
      version: version,
      author: author,
      description: description,
      homePage: homePage,
      sourceType: sourceType,
      sourceUrl: sourceUrl,
      runtimeKind: runtimeKind,
      entryJs: entryJs,
      entryCss: entryCss,
      hasSandboxUi: hasSandboxUi,
      sandboxUrl: sandboxUrl,
      isEnabled: isEnabled ?? this.isEnabled,
      loadOrder: loadOrder ?? this.loadOrder,
      hooks: hooks ?? this.hooks,
      settings: settings ?? this.settings,
      logsCount: logsCount ?? this.logsCount,
      logs: logs ?? this.logs,
      files: files,
    );
  }
}

@immutable
class PluginTemplateInfo {
  const PluginTemplateInfo({
    required this.templateId,
    required this.slug,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.runtimeKind,
    required this.tags,
    required this.installed,
  });

  final String templateId;
  final String slug;
  final String name;
  final String version;
  final String author;
  final String description;
  final String runtimeKind;
  final List<String> tags;
  final bool installed;

  factory PluginTemplateInfo.fromJson(Map<String, dynamic> j) {
    final rawTags = j['tags'];
    return PluginTemplateInfo(
      templateId: (j['templateId'] ?? '').toString(),
      slug: (j['slug'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      version: (j['version'] ?? '1.0.0').toString(),
      author: (j['author'] ?? '墨屿官方').toString(),
      description: (j['description'] ?? '').toString(),
      runtimeKind: (j['runtimeType'] ?? 'declarative').toString(),
      tags: rawTags is List ? rawTags.map((e) => e.toString()).toList() : const [],
      installed: j['installed'] == true,
    );
  }
}
