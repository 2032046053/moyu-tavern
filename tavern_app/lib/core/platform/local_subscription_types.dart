import 'package:flutter/foundation.dart';

/// 本机订阅通道类型（直接在现有客户端内无缝接管生成，不另开空白窗口）
enum LocalSubscriptionKind {
  none,
  gemini,
  chatgpt,
}

extension LocalSubscriptionKindMeta on LocalSubscriptionKind {
  String get displayLabel => switch (this) {
        LocalSubscriptionKind.none => '未连接',
        LocalSubscriptionKind.gemini => 'Gemini 订阅',
        LocalSubscriptionKind.chatgpt => 'ChatGPT 订阅',
      };

  String get shortBadge => switch (this) {
        LocalSubscriptionKind.none => '',
        LocalSubscriptionKind.gemini => '本机 Gemini',
        LocalSubscriptionKind.chatgpt => '本机 ChatGPT',
      };
}

@immutable
class LocalSubscriptionModel {
  const LocalSubscriptionModel({
    required this.id,
    required this.name,
    this.effort = 'auto',
  });

  final String id;
  final String name;
  final String effort;

  int get inferredContextTokens {
    final lower = id.toLowerCase();
    if (lower.contains('gemini') || lower.contains('orchestrator')) {
      return 1000000;
    }
    if (lower.contains('claude')) return 200000;
    if (lower.contains('gpt-5') || lower.contains('gpt-4.1')) return 400000;
    return 131072;
  }
}

@immutable
class LocalSubscriptionState {
  const LocalSubscriptionState({
    this.kind = LocalSubscriptionKind.none,
    this.activeModel,
    this.models = const [],
    this.quota,
    this.accountSummary = '',
  });

  const LocalSubscriptionState.disconnected()
      : kind = LocalSubscriptionKind.none,
        activeModel = null,
        models = const [],
        quota = null,
        accountSummary = '';

  final LocalSubscriptionKind kind;
  final LocalSubscriptionModel? activeModel;
  final List<LocalSubscriptionModel> models;
  final Map<String, dynamic>? quota;
  final String accountSummary;

  bool get isActive =>
      kind != LocalSubscriptionKind.none && activeModel != null;
  bool get isGemini => kind == LocalSubscriptionKind.gemini && activeModel != null;
  bool get isChatGpt =>
      kind == LocalSubscriptionKind.chatgpt && activeModel != null;
  bool get needsChatGptReconnect => isChatGpt && models.isEmpty;

  String get activeModelId => activeModel?.id ?? '';
  String get activeModelName => activeModel?.name ?? activeModel?.id ?? '';

  /// 当当前订阅模型遭遇算力满载（at capacity）时，智能推荐一个同订阅内的低拥堵备用模型
  LocalSubscriptionModel? suggestFallbackModel() {
    if (!isActive || models.length < 2) return null;
    final currentId = activeModelId;
    final candidates = models.where((m) => m.id != currentId).toList();
    if (candidates.isEmpty) return null;
    // 优先挑选实测拥堵度较低的兄弟模型（terra / 6.1-sol / 6-sol / flash / mini / sonnet）
    const preferredHints = <String>[
      'terra',
      '6.1-sol',
      '6-sol',
      'flash',
      'mini',
      'sonnet',
    ];
    for (final hint in preferredHints) {
      for (final m in candidates) {
        if (m.id.toLowerCase().contains(hint)) {
          return m;
        }
      }
    }
    return candidates.first;
  }

  LocalSubscriptionState copyWith({
    LocalSubscriptionKind? kind,
    LocalSubscriptionModel? activeModel,
    List<LocalSubscriptionModel>? models,
    Map<String, dynamic>? quota,
    String? accountSummary,
  }) {
    return LocalSubscriptionState(
      kind: kind ?? this.kind,
      activeModel: activeModel ?? this.activeModel,
      models: models ?? this.models,
      quota: quota ?? this.quota,
      accountSummary: accountSummary ?? this.accountSummary,
    );
  }
}

class LocalConnectResult {
  const LocalConnectResult({
    required this.kind,
    required this.models,
    this.quota,
    this.accountSummary = '',
  });

  final LocalSubscriptionKind kind;
  final List<LocalSubscriptionModel> models;
  final Map<String, dynamic>? quota;
  final String accountSummary;
}

class LocalStreamEvent {
  const LocalStreamEvent.delta(this.textDelta)
      : usage = null,
        done = false;

  const LocalStreamEvent.done({this.usage})
      : textDelta = null,
        done = true;

  final String? textDelta;
  final Map<String, dynamic>? usage;
  final bool done;
}

/// 识别上游订阅模型算力满载 / 服务器繁忙文案（与个人额度用完区分）
bool isSubscriptionCapacityErrorText(String text) {
  final lower = text.toLowerCase();
  return lower.contains('at capacity') ||
      lower.contains('server_overloaded') ||
      lower.contains('server_is_overloaded') ||
      lower.contains('overloaded') ||
      lower.contains('算力满载') ||
      lower.contains('resource_exhausted') ||
      lower.contains('too busy') ||
      lower.contains('temporarily unavailable') ||
      lower.contains('http 503') ||
      lower.contains('http 529');
}

class LocalSubscriptionException implements Exception {
  const LocalSubscriptionException(this.message, {this.atCapacity = false});

  final String message;
  final bool atCapacity;

  @override
  String toString() => message;
}

/// 将 OpenAI 格式 messages 列表拼装为 agy 非交互文本提示词（与后端 gemini_plan.build_prompt 对齐）
String buildLocalAgyPrompt(List<Map<String, String>> messages) {
  final systemParts = <String>[];
  final conversation = <String>[];
  var trailingPrefill = '';

  for (var i = 0; i < messages.length; i++) {
    final msg = messages[i];
    final role = (msg['role'] ?? '').trim();
    final content = (msg['content'] ?? '').trim();
    if (content.isEmpty) continue;
    if (role == 'system' || role == 'developer') {
      systemParts.add(content);
    } else if (role == 'user') {
      conversation.add('User: $content');
    } else if (role == 'assistant') {
      if (i == messages.length - 1) {
        trailingPrefill = content;
      } else {
        conversation.add('Assistant: $content');
      }
    }
  }

  final sections = <String>[];
  if (systemParts.isNotEmpty) {
    sections.add('[System Instructions]\n${systemParts.join('\n\n')}');
  }
  if (conversation.isNotEmpty) {
    sections.add('[Chat History]\n${conversation.join('\n\n')}');
  }
  if (trailingPrefill.isNotEmpty) {
    sections.add('[Continue from the following assistant start]\nAssistant: $trailingPrefill');
  } else {
    sections.add('Assistant:');
  }
  return sections.join('\n\n');
}

/// 解析 `agy models` 标准输出（格式：`<model-id>\t<display-name>`）
List<LocalSubscriptionModel> parseAgyModelsOutput(String stdout) {
  final result = <LocalSubscriptionModel>[];
  for (final raw in stdout.split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('Fetching')) continue;
    final tabIdx = line.indexOf('\t');
    final id = (tabIdx >= 0 ? line.substring(0, tabIdx) : line).trim();
    if (id.isEmpty) continue;
    final name = tabIdx >= 0 ? line.substring(tabIdx + 1).trim() : id;
    result.add(LocalSubscriptionModel(
      id: id,
      name: name.isNotEmpty ? name : id,
      effort: _effortFromModelId(id),
    ));
  }
  return result;
}

String _effortFromModelId(String id) {
  final lower = id.toLowerCase();
  for (final level in const ['xhigh', 'high', 'medium', 'low']) {
    if (lower.endsWith('-$level') || lower.endsWith(level)) return level;
  }
  return 'auto';
}

/// 归一化 `agy usage --output-format json` 输出供额度胶囊展示
Map<String, dynamic> normalizeAgyUsageJson(dynamic raw) {
  if (raw is! Map) {
    return const {'error': '额度数据异常'};
  }
  final cmd = raw['command'];
  final data = cmd is Map ? cmd['data'] : null;
  final groups = data is Map ? data['groups'] : null;
  double? fiveH;
  double? weekly;
  final bucketsOut = <Map<String, dynamic>>[];

  if (groups is List) {
    for (final g in groups) {
      if (g is! Map) continue;
      final buckets = g['buckets'];
      if (buckets is! List) continue;
      for (final b in buckets) {
        if (b is! Map) continue;
        final window = (b['window'] ?? '').toString().toLowerCase();
        final frac = _parseFraction(b['remaining_fraction']);
        bucketsOut.add({
          'id': b['id'],
          'name': b['name'],
          'window': window,
          'remaining_fraction': b['remaining_fraction'],
        });
        if (window == '5h' && fiveH == null) {
          fiveH = frac;
        } else if (window == 'weekly' && weekly == null) {
          weekly = frac;
        }
      }
    }
  }

  return {
    'remaining_5h_fraction': fiveH,
    'remaining_weekly_fraction': weekly,
    'buckets': bucketsOut,
  };
}

double? _parseFraction(dynamic val) {
  if (val == null) return null;
  final f = double.tryParse(val.toString());
  if (f == null) return null;
  if (f >= 0.0 && f <= 1.0) return f;
  if (f > 1.0 && f <= 100.0) return f / 100.0;
  return null;
}

final RegExp _completeStatusBlockRe = RegExp(
  r'<status(?=[\s/>]|$)[^>]*>[\s\S]*?</status\s*>',
  caseSensitive: false,
);
final RegExp _partialStatusTailRe = RegExp(
  r'<status(?=[\s/>]|$)[\s\S]*$',
  caseSensitive: false,
);
final RegExp _completeImgPromptBlockRe = RegExp(
  r'<img_prompt(?=[\s/>]|$)[^>]*>[\s\S]*?</img_prompt\s*>',
  caseSensitive: false,
);
final RegExp _partialImgPromptTailRe = RegExp(
  r'<img_prompt(?=[\s/>]|$)[\s\S]*$',
  caseSensitive: false,
);
final RegExp _choiceOpenTagRe = RegExp(
  r'<(moyu_choices|options|option_box|option_list|choices|choice_box|branches|next_options|next_actions|suggestions|quick_replies|选项|剧情选项|行动选项|分支选项|推荐选项|小此选项)(?=[\s/>]|$)[^>]*>',
  caseSensitive: false,
);

final RegExp _completeBackendMetaBlockRe = RegExp(
  r'(?:\\n|\r?\n)*<(?:current_event(?=[\s/>]|$)[^>]*>[\s\S]*?</current_event\s*>|progress(?![^>]*\b(?:value|max)\s*=)(?=[\s/>]|$)[^>]*>[\s\S]*?</progress\s*>)(?:\\n)*',
  caseSensitive: false,
);
final RegExp _partialBackendMetaTailRe = RegExp(
  r'(?:\\n)*\s*<(?:current_event(?=[\s/>]|$)|progress(?![^>]*\b(?:value|max)\s*=)(?=[\s/>]|$))[\s\S]*$',
  caseSensitive: false,
);
final RegExp _leadingEscapedNewlinesRe = RegExp(r'^(?:\s*\\n)+\s*');
final RegExp _incompleteOpenTagPrefixRe = RegExp(r'^<[a-zA-Z_]*$');

/// 流式预览阶段剥离已闭合或尾部尚未闭合的 `<status>` / `<img_prompt>` / `<current_event>` / `<progress>` / 未闭合选项标签，避免原始协议块闪烁进正文
String stripPartialLocalStatusForDisplay(String raw) {
  if (!raw.contains('<') && !raw.trimLeft().startsWith(r'\n')) return raw;
  var out = raw.replaceAll(_completeStatusBlockRe, '');
  out = out.replaceAll(_partialStatusTailRe, '');
  out = out.replaceAll(_completeImgPromptBlockRe, '');
  out = out.replaceAll(_partialImgPromptTailRe, '');
  out = out.replaceAll(_completeBackendMetaBlockRe, '');
  out = out.replaceAll(_partialBackendMetaTailRe, '');
  if (_leadingEscapedNewlinesRe.hasMatch(out)) {
    final rest = out.replaceFirst(_leadingEscapedNewlinesRe, '');
    if (rest.isEmpty || _incompleteOpenTagPrefixRe.hasMatch(rest)) return '';
    out = rest;
  }
  // 仅剥离最后一个尚未闭合的选项标签（已闭合的留给 PresetChoiceParser 解析）
  final openMatches = _choiceOpenTagRe.allMatches(out).toList();
  for (var i = openMatches.length - 1; i >= 0; i--) {
    final m = openMatches[i];
    final tagName = m.group(1) ?? '';
    if (tagName.isEmpty) continue;
    final afterOpen = out.substring(m.end);
    final closeRe = RegExp(
      '</${RegExp.escape(tagName)}\\s*>',
      caseSensitive: false,
    );
    if (!closeRe.hasMatch(afterOpen)) {
      out = out.substring(0, m.start);
      break;
    }
  }
  return out.trimRight();
}
