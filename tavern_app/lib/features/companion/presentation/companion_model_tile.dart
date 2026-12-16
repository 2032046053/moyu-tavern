import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/audio/character_tts_service.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';

const _modelPath = '/api/companion-model';

final _optionsProvider = FutureProvider.autoDispose((ref) {
  ref.watch(authControllerProvider.select((s) => s.user?.id));
  return TavernApiClient.instance.getJson(_modelPath);
});

class _Choice {
  const _Choice(this.channel, this.id, this.title, [this.detail = '']);

  final String channel;
  final String id;
  final String title;
  final String detail;

  static List<_Choice> fromOptions(Map<String, dynamic> data) {
    return [
      const _Choice('follow', '', '跟随酒馆模型'),
      const _Choice('custom', '', '伴侣专用接口'),
      for (final item in (data['saved'] as List).whereType<Map>())
        _Choice('saved', item['id'], '个人 · ${item['label']}',
            '${item['model']}  ${item['baseUrl']}'),
      for (final name in (data['global'] as List).whereType<String>())
        _Choice('global', name, '站长提供 · $name'),
      for (final item in (data['official'] as List).whereType<Map>())
        _Choice(
            'official',
            item['id'],
            '官方计费 · ${item['displayName']}',
            '按百万 Token 计费\n输入 ¥${item['inputPricePerM']} · 缓存 ¥${item['cachedInputPricePerM']}\n'
                '输出 ¥${item['outputPricePerM']} · 钱包余额 ¥${data['balance']}'),
    ];
  }
}

class CompanionModelTile extends ConsumerWidget {
  const CompanionModelTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = TavernApiClient.instance;
    final tokens = context.tavernTokens;
    final online = api.hasToken && api.planKind == null;
    final options = online ? ref.watch(_optionsProvider) : null;
    final data = options?.asData?.value;
    final choices = data == null ? <_Choice>[] : _Choice.fromOptions(data);
    final current = choices
        .where((item) =>
            item.channel == data?['channel'] &&
            (item.channel == 'custom' || item.id == data?['modelId']))
        .firstOrNull;
    String label;
    if (api.planKind != null) {
      label = '使用当前本地订阅模型';
    } else if (!online) {
      label = '登录后可设置独立模型';
    } else if (options!.hasError) {
      label = '加载失败，点击重试';
    } else if (data == null) {
      label = '正在读取模型…';
    } else if (current?.channel == 'custom') {
      label = '伴侣专用 · ${data['modelId']}';
    } else {
      label = current?.title ?? '模型已不可用，请重新选择';
    }
    final activePresetId = (data?['presetId'] ?? '').toString();
    if (activePresetId.isNotEmpty && data != null) {
      final presetMatch = (data['presets'] as List? ?? const [])
          .whereType<Map>()
          .where((p) => p['id']?.toString() == activePresetId)
          .firstOrNull;
      if (presetMatch != null) {
        label = '$label · 预设: ${presetMatch['name']}';
      }
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text('模型接入',
          style: TextStyle(fontSize: 14, color: tokens.primaryText)),
      subtitle: Text(label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: tokens.secondaryText)),
      trailing: online
          ? Icon(Icons.chevron_right_rounded, color: tokens.secondaryText)
          : null,
      onTap: !online
          ? null
          : () async {
              if (data == null) {
                ref.invalidate(_optionsProvider);
                return;
              }
              final saved = await showDialog<bool>(
                context: context,
                barrierDismissible: false,
                builder: (_) => _ModelDialog(
                    data: data, choices: choices, current: current),
              );
              if (context.mounted && saved == true) {
                ref.invalidate(_optionsProvider);
              }
            },
    );
  }
}

class _ModelDialog extends StatefulWidget {
  const _ModelDialog(
      {required this.data, required this.choices, required this.current});

  final Map<String, dynamic> data;
  final List<_Choice> choices;
  final _Choice? current;

  @override
  State<_ModelDialog> createState() => _ModelDialogState();
}

class _ModelDialogState extends State<_ModelDialog> {
  final _api = TavernApiClient.instance;
  late final int _epoch;
  late _Choice? _choice = widget.current;
  late String _presetId = (widget.data['presetId'] ?? '').toString();
  late final _url = TextEditingController(text: widget.data['baseUrl']);
  late final _model = TextEditingController(
    text: widget.current?.channel == 'custom' ? widget.data['modelId'] : '',
  );
  final _key = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _epoch = _api.sessionEpoch;
  }

  @override
  void dispose() {
    _url.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final choice = _choice;
    if (_busy || choice == null) return;
    final custom = choice.channel == 'custom';
    if (custom && [_url, _model, _key].any((c) => c.text.trim().isEmpty)) {
      setState(() => _error = '请填写接口地址、模型名称和 API Key');
      return;
    }
    if (custom &&
        (_url.text.length > 512 ||
            _model.text.length > 256 ||
            _key.text.length > 2048)) {
      setState(() => _error = '接口地址、模型名称或密钥过长，请检查填写内容');
      return;
    }
    if (_epoch != _api.sessionEpoch) {
      setState(() => _error = '登录账号已切换，请重新打开设置');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final initialPresetId = (widget.data['presetId'] ?? '').toString();
      await _api.putJson(_modelPath, {
        'channel': choice.channel,
        if (_presetId.isNotEmpty || _presetId != initialPresetId)
          'presetId': _presetId,
        'modelId': custom ? _model.text.trim() : choice.id,
        if (custom) 'baseUrl': _url.text.trim(),
        if (custom) 'apiKey': _key.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error is ApiException ? error.message : '保存失败，请检查网络后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        backgroundColor: tokens.surfaceElevated,
        title: const Text('伴侣模型接入'),
        scrollable: true,
        content: SizedBox(
          width: 410,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('用于本账号的伴侣私聊和「TA 的手机」',
                  style: TextStyle(fontSize: 13, color: tokens.secondaryText)),
              DropdownButton<_Choice>(
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                style: TextStyle(color: tokens.primaryText, fontSize: 14),
                hint: const Text('请选择模型'),
                value: _choice,
                items: [
                  for (final option in widget.choices)
                    DropdownMenuItem(
                      value: option,
                      child:
                          Text(option.title, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                          _choice = value;
                          _error = null;
                        }),
              ),
              if (_choice?.detail.isNotEmpty == true)
                Text(_choice!.detail,
                    style:
                        TextStyle(fontSize: 13, color: tokens.secondaryText)),
              if (_choice?.channel == 'custom') ...[
                TextField(
                  controller: _url,
                  enabled: !_busy,
                  style: TextStyle(color: tokens.primaryText),
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                      labelText: '兼容接口地址', hintText: 'https://…/v1'),
                ),
                TextField(
                  controller: _model,
                  enabled: !_busy,
                  style: TextStyle(color: tokens.primaryText),
                  decoration: const InputDecoration(labelText: '模型名称'),
                ),
                TextField(
                  controller: _key,
                  enabled: !_busy,
                  style: TextStyle(color: tokens.primaryText),
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'API Key'),
                ),
                const SizedBox(height: 8),
                Text('专用配置保存在服务器。修改时请重新填写密钥。',
                    style:
                        TextStyle(fontSize: 12, color: tokens.secondaryText)),
              ] else if (widget.current?.channel == 'custom')
                const Text('保存后将清除原伴侣专用接口和密钥。'),
              const SizedBox(height: 12),
              Text('文风预设（可选 · 保留微信短气泡节奏）',
                  style: TextStyle(fontSize: 12.5, color: tokens.secondaryText)),
              Builder(builder: (_) {
                final presets = (widget.data['presets'] as List? ?? const [])
                    .whereType<Map>()
                    .toList();
                final validIds = presets.map((p) => p['id']?.toString() ?? '').toSet();
                final effectivePreset = validIds.contains(_presetId) ? _presetId : '';
                return DropdownButton<String>(
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  style: TextStyle(color: tokens.primaryText, fontSize: 13.5),
                  value: effectivePreset,
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('默认伴侣风格（不使用预设）', overflow: TextOverflow.ellipsis),
                    ),
                    for (final p in presets)
                      DropdownMenuItem(
                        value: (p['id'] ?? '').toString(),
                        child: Text(
                          '${p['name'] ?? '预设'}${p['isOfficial'] == true ? '（官方）' : ''}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                            _presetId = v ?? '';
                            _error = null;
                          }),
                );
              }),
              if (_error != null)
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: const Text('取消')),
          FilledButton(
            onPressed: _busy || _choice == null ? null : _save,
            child: Text(_busy ? '保存中…' : '保存'),
          ),
        ],
      ),
    );
  }
}

/// 打开单角色专属模型与文风预设配置弹窗（支持私聊与群聊成员独立配置）。
Future<bool> showCharacterModelPresetSheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  String initialPresetId = '',
  Map<String, dynamic> initialLlmConfig = const <String, dynamic>{},
  String initialVoiceId = '',
  String initialVoiceReplyMode = 'occasional',
}) async {
  final api = TavernApiClient.instance;
  if (!api.hasToken) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('请先登录后再配置角色专属模型与预设'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return false;
  }

  Map<String, dynamic> data;
  try {
    data = await api.getJson(_modelPath);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e is ApiException ? e.message : '读取模型与预设列表失败'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
    return false;
  }
  var voicePresets = VoicePresetOption.defaults;
  try {
    final ttsRes = await api.getJson('/api/tts/presets');
    final raw = (ttsRes['presets'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => VoicePresetOption.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    if (raw.isNotEmpty) voicePresets = raw;
  } catch (_) {}
  if (!context.mounted) return false;

  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CharacterModelDialog(
      characterId: characterId,
      characterName: characterName,
      data: data,
      initialPresetId: initialPresetId,
      initialLlmConfig: initialLlmConfig,
      initialVoiceId: initialVoiceId,
      initialVoiceReplyMode: initialVoiceReplyMode,
      voicePresets: voicePresets,
    ),
  );
  return saved == true;
}

class _CharacterModelDialog extends StatefulWidget {
  const _CharacterModelDialog({
    required this.characterId,
    required this.characterName,
    required this.data,
    required this.initialPresetId,
    required this.initialLlmConfig,
    required this.initialVoiceId,
    required this.initialVoiceReplyMode,
    required this.voicePresets,
  });

  final String characterId;
  final String characterName;
  final Map<String, dynamic> data;
  final String initialPresetId;
  final Map<String, dynamic> initialLlmConfig;
  final String initialVoiceId;
  final String initialVoiceReplyMode;
  final List<VoicePresetOption> voicePresets;

  @override
  State<_CharacterModelDialog> createState() => _CharacterModelDialogState();
}

class _CharacterModelDialogState extends State<_CharacterModelDialog> {
  static const _inheritChoice = _Choice('__inherit__', '', '跟随伴侣全局默认');

  final _api = TavernApiClient.instance;
  late final List<_Choice> _choices = [
    _inheritChoice,
    ..._Choice.fromOptions(widget.data),
  ];
  late _Choice _choice = _resolveInitialChoice();
  late String _presetId = widget.initialPresetId;
  late String _voiceId = widget.initialVoiceId;
  late String _voiceReplyMode =
      const {'off', 'occasional', 'always'}.contains(widget.initialVoiceReplyMode)
          ? widget.initialVoiceReplyMode
          : 'occasional';
  late final _url = TextEditingController(
    text: (widget.initialLlmConfig['baseUrl'] ?? '').toString(),
  );
  late final _model = TextEditingController(
    text: widget.initialLlmConfig['channel'] == 'custom'
        ? (widget.initialLlmConfig['modelId'] ?? '').toString()
        : '',
  );
  final _key = TextEditingController();
  bool _busy = false;
  String? _error;

  _Choice _resolveInitialChoice() {
    if (widget.initialLlmConfig['isCustomOverride'] != true) {
      return _inheritChoice;
    }
    final ch = (widget.initialLlmConfig['channel'] ?? '').toString();
    final mid = (widget.initialLlmConfig['modelId'] ?? '').toString();
    final match = _choices
        .where((c) => c.channel == ch && (ch == 'custom' || c.id == mid))
        .firstOrNull;
    return match ?? _inheritChoice;
  }

  @override
  void dispose() {
    _url.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final isInherit = _choice.channel == '__inherit__';
    final isCustom = _choice.channel == 'custom';
    final hadCustom =
        widget.initialLlmConfig['isCustomOverride'] == true &&
        widget.initialLlmConfig['channel'] == 'custom' &&
        widget.initialLlmConfig['hasApiKey'] == true;

    if (isCustom &&
        ([_url, _model].any((c) => c.text.trim().isEmpty) ||
            (!hadCustom && _key.text.trim().isEmpty))) {
      setState(() => _error = '请填写接口地址、模型名称和 API Key');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final payload = <String, dynamic>{
      'presetId': _presetId,
      'voiceId': _voiceId,
      'voiceReplyMode': _voiceReplyMode,
      if (isInherit)
        'clearLlmConfig': true
      else
        'llmConfig': {
          'channel': _choice.channel,
          'modelId': isCustom ? _model.text.trim() : _choice.id,
          if (isCustom) 'baseUrl': _url.text.trim(),
          if (isCustom && _key.text.trim().isNotEmpty)
            'apiKey': _key.text.trim(),
        },
    };

    try {
      try {
        await _api.patchJson('/api/companions/${widget.characterId}', payload);
      } on ApiException catch (e) {
        if (e.statusCode == 404) {
          await _api.postJson('/api/companions', {
            'characterId': widget.characterId,
          });
          await _api.patchJson('/api/companions/${widget.characterId}', payload);
        } else {
          rethrow;
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error is ApiException ? error.message : '保存失败，请检查网络后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final presets = (widget.data['presets'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    final validIds = presets.map((p) => p['id']?.toString() ?? '').toSet();
    final effectivePreset = validIds.contains(_presetId) ? _presetId : '';

    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        backgroundColor: tokens.surfaceElevated,
        title: Text(
          '${widget.characterName} · 模型与预设',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        scrollable: true,
        content: SizedBox(
          width: 410,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '专属配置将同时用于该角色的私聊与群聊发言',
                style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
              ),
              const SizedBox(height: 10),
              Text(
                '专属模型接入',
                style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
              ),
              DropdownButton<_Choice>(
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                style: TextStyle(color: tokens.primaryText, fontSize: 14),
                value: _choice,
                items: [
                  for (final option in _choices)
                    DropdownMenuItem(
                      value: option,
                      child: Text(option.title, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value == null) return;
                        setState(() {
                          _choice = value;
                          _error = null;
                        });
                      },
              ),
              if (_choice.detail.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    _choice.detail,
                    style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
                  ),
                ),
              if (_choice.channel == 'custom') ...[
                TextField(
                  controller: _url,
                  enabled: !_busy,
                  style: TextStyle(color: tokens.primaryText),
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '兼容接口地址',
                    hintText: 'https://…/v1',
                  ),
                ),
                TextField(
                  controller: _model,
                  enabled: !_busy,
                  style: TextStyle(color: tokens.primaryText),
                  decoration: const InputDecoration(labelText: '模型名称'),
                ),
                TextField(
                  controller: _key,
                  enabled: !_busy,
                  style: TextStyle(color: tokens.primaryText),
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'API Key',
                    hintText: widget.initialLlmConfig['hasApiKey'] == true
                        ? '留空则沿用已保存的密钥'
                        : null,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                '专属文风预设',
                style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
              ),
              DropdownButton<String>(
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                style: TextStyle(color: tokens.primaryText, fontSize: 13.5),
                value: effectivePreset,
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text(
                      '跟随角色默认 / 伴侣全局设置',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  for (final p in presets)
                    DropdownMenuItem(
                      value: (p['id'] ?? '').toString(),
                      child: Text(
                        '${p['name'] ?? '预设'}${p['isOfficial'] == true ? '（官方）' : ''}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (v) => setState(() {
                          _presetId = v ?? '';
                          _error = null;
                        }),
              ),
              const SizedBox(height: 12),
              Text(
                '专属声线（用于私聊与群聊语音消息）',
                style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
              ),
              Builder(builder: (_) {
                final validVoices = widget.voicePresets.map((v) => v.id).toSet();
                final effectiveVoice =
                    validVoices.contains(_voiceId) ? _voiceId : '';
                return DropdownButton<String>(
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  style: TextStyle(color: tokens.primaryText, fontSize: 13.5),
                  value: effectiveVoice,
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text(
                        '自动匹配角色声线',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    for (final vp in widget.voicePresets)
                      DropdownMenuItem(
                        value: vp.id,
                        child: Text(
                          '${vp.label}（${vp.badge}）',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                            _voiceId = v ?? '';
                            _error = null;
                          }),
                );
              }),
              const SizedBox(height: 10),
              Text(
                '语音消息偏好',
                style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
              ),
              DropdownButton<String>(
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                style: TextStyle(color: tokens.primaryText, fontSize: 13.5),
                value: _voiceReplyMode,
                items: const [
                  DropdownMenuItem(
                    value: 'off',
                    child: Text('关闭（仅发文字，仍可长按转语音）'),
                  ),
                  DropdownMenuItem(
                    value: 'occasional',
                    child: Text('偶尔发语音（自然穿插语音条）'),
                  ),
                  DropdownMenuItem(
                    value: 'always',
                    child: Text('优先发语音（每轮优先语音回复）'),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (v) => setState(() {
                          _voiceReplyMode = v ?? 'occasional';
                          _error = null;
                        }),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: Text(_busy ? '保存中…' : '保存'),
          ),
        ],
      ),
    );
  }
}
