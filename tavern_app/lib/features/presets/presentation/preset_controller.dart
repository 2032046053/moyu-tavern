import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../domain/prompt_preset.dart';

const String _kDefaultPresetPrefKey = 'moyu_default_preset_id';

@immutable
class PresetLibraryState {
  const PresetLibraryState({
    this.presets = const [],
    this.defaultPresetId = 'preset_default',
    this.isLoading = false,
    this.error,
  });

  final List<PromptPresetModel> presets;
  final String defaultPresetId;
  final bool isLoading;
  final String? error;

  PresetLibraryState copyWith({
    List<PromptPresetModel>? presets,
    String? defaultPresetId,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return PresetLibraryState(
      presets: presets ?? this.presets,
      defaultPresetId: defaultPresetId ?? this.defaultPresetId,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class PresetLibraryController extends StateNotifier<PresetLibraryState> {
  PresetLibraryController()
      : super(PresetLibraryState(presets: PromptPresetModel.fallbackBuiltins())) {
    unawaited(_loadLocalDefaultPreset());
    refresh();
  }

  Future<void> _loadLocalDefaultPreset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kDefaultPresetPrefKey)?.trim();
      if (mounted && saved != null && saved.isNotEmpty) {
        state = state.copyWith(defaultPresetId: saved);
      }
    } catch (_) {}
  }

  Future<void> _saveLocalDefaultPreset(String presetId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kDefaultPresetPrefKey, presetId);
    } catch (_) {}
  }

  Future<void> setDefaultPreset(String presetId) async {
    final clean = presetId.trim().isEmpty ? 'preset_default' : presetId.trim();
    state = state.copyWith(defaultPresetId: clean);
    unawaited(_saveLocalDefaultPreset(clean));
    if (!TavernApiClient.instance.hasToken) return;
    final resp = await TavernApiClient.instance.putJson(
      '/api/presets/default',
      {'presetId': clean},
    );
    final resolved = (resp['defaultPresetId'] ?? clean).toString().trim();
    if (mounted && resolved.isNotEmpty) {
      state = state.copyWith(defaultPresetId: resolved);
      unawaited(_saveLocalDefaultPreset(resolved));
    }
  }

  Future<void> refresh() async {
    if (!TavernApiClient.instance.hasToken) {
      // 游客模式刷新时保留本次会话导入或创建的本地预设，避免离开重进后丢失
      final builtins = PromptPresetModel.fallbackBuiltins();
      final builtinIds = builtins.map((e) => e.id).toSet();
      final localCustom = state.presets
          .where((p) => !p.isOfficial && !builtinIds.contains(p.id))
          .toList();
      state = state.copyWith(
        presets: [...builtins, ...localCustom],
        isLoading: false,
        clearError: true,
      );
      return;
    }
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final resp = await TavernApiClient.instance.getJson('/api/presets');
      final raw = resp['presets'] as List<dynamic>? ?? const [];
      final list = raw
          .whereType<Map<String, dynamic>>()
          .map(PromptPresetModel.fromJson)
          .toList();
      final serverDefault = (resp['defaultPresetId'] ?? '').toString().trim();
      final resolvedDefault =
          serverDefault.isNotEmpty ? serverDefault : state.defaultPresetId;
      state = state.copyWith(
        presets: list.isNotEmpty ? list : PromptPresetModel.fallbackBuiltins(),
        defaultPresetId: resolvedDefault,
        isLoading: false,
      );
      if (serverDefault.isNotEmpty) {
        unawaited(_saveLocalDefaultPreset(serverDefault));
      }
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
      );
    }
  }

  Future<PromptPresetModel> createPreset({
    required String name,
    String description = '',
    String? cloneFromId,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      final base = state.presets.firstWhere(
        (p) => p.id == cloneFromId,
        orElse: () => state.presets.first,
      );
      final local = base.copyWith(
        id: 'pst_local_${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        description: description.isEmpty ? base.description : description,
        isOfficial: false,
      );
      state = state.copyWith(presets: [...state.presets, local]);
      return local;
    }
    final resp = await TavernApiClient.instance.postJson('/api/presets', {
      'name': name,
      'description': description,
      if (cloneFromId != null) 'cloneFromId': cloneFromId,
    });
    final created = PromptPresetModel.fromJson(
      resp['preset'] as Map<String, dynamic>,
    );
    state = state.copyWith(presets: [...state.presets, created]);
    return created;
  }

  Future<PromptPresetModel> savePreset(PromptPresetModel edited) async {
    if (!TavernApiClient.instance.hasToken) {
      if (edited.isOfficial) {
        final cloned = edited.copyWith(
          id: 'pst_local_${DateTime.now().millisecondsSinceEpoch}',
          name: '${edited.name}（我的定制）',
          isOfficial: false,
        );
        state = state.copyWith(presets: [...state.presets, cloned]);
        return cloned;
      }
      state = state.copyWith(
        presets: [
          for (final p in state.presets) p.id == edited.id ? edited : p,
        ],
      );
      return edited;
    }
    final resp = await TavernApiClient.instance.patchJson(
      '/api/presets/${edited.id}',
      {
        'name': edited.name,
        'description': edited.description,
        'sampling': edited.sampling.toJson(),
        'prompts': edited.prompts.map((e) => e.toJson()).toList(),
      },
    );
    final saved = PromptPresetModel.fromJson(
      resp['preset'] as Map<String, dynamic>,
    );
    final clonedFromOfficial = resp['clonedFromOfficial'] == true;
    if (clonedFromOfficial) {
      state = state.copyWith(presets: [...state.presets, saved]);
    } else {
      state = state.copyWith(
        presets: [
          for (final p in state.presets) p.id == saved.id ? saved : p,
        ],
      );
    }
    return saved;
  }

  static List<Map<String, dynamic>> _extractLocalRegexScripts(
    Map<String, dynamic> decoded,
  ) {
    final collected = <Map<String, dynamic>>[];
    void collect(dynamic raw) {
      if (raw is List) {
        for (final item in raw.whereType<Map>()) {
          if (item['findRegex'] is String) {
            collected.add(Map<String, dynamic>.from(item));
          }
        }
      } else if (raw is Map) {
        if (raw['findRegex'] is String) {
          collected.add(Map<String, dynamic>.from(raw));
        } else {
          for (final key in const ['regexes', 'regex_scripts', 'scripts', 'regex']) {
            if (raw[key] is List) {
              collect(raw[key]);
            }
          }
        }
      }
    }

    final ext = decoded['extensions'];
    if (ext is Map) {
      for (final key in const [
        'regex_scripts',
        'regex',
        'regexes',
        'preset_regex',
        'presetRegex',
        'RegexBinding',
        'regexBinding',
        'tavern_helper',
        'JS-Slash-Runner',
      ]) {
        collect(ext[key]);
      }
      final spreset = ext['SPreset'] ?? ext['spreset'];
      if (spreset is Map) {
        collect(spreset['RegexBinding'] ?? spreset['regexBinding']);
        collect(spreset);
      }
    }
    collect(decoded['regex_scripts']);
    collect(decoded['regexes']);
    collect(decoded['regex']);
    final sampling = decoded['sampling'];
    if (sampling is Map) {
      collect(sampling['regex_scripts']);
    }
    return collected;
  }

  Future<PromptPresetModel> importPresetJson(
    String rawJson, {
    String? customName,
  }) async {
    final cleanedRaw = rawJson.replaceFirst('\uFEFF', '');
    if (!TavernApiClient.instance.hasToken) {
      final decoded = jsonDecode(cleanedRaw) as Map<String, dynamic>;
      final baseSampling = PresetSampling.fromJson(
        decoded['sampling'] as Map<String, dynamic>? ?? decoded,
      );
      final localRegex = _extractLocalRegexScripts(decoded);
      final local = PromptPresetModel(
        id: 'pst_local_${DateTime.now().millisecondsSinceEpoch}',
        name: (customName != null && customName.trim().isNotEmpty)
            ? customName.trim()
            : (decoded['preset_name']?.toString() ??
                decoded['name']?.toString() ??
                '导入预设'),
        description: decoded['description']?.toString() ?? '本地导入预设',
        isOfficial: false,
        sampling: localRegex.isNotEmpty
            ? baseSampling.copyWith(regexScripts: localRegex)
            : baseSampling,
        prompts: (decoded['prompts'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PromptEntry.fromJson)
            .toList(),
      );
      state = state.copyWith(presets: [...state.presets, local]);
      return local;
    }
    final resp = await TavernApiClient.instance.postJson(
      '/api/presets/import',
      {
        'rawJson': cleanedRaw,
        if (customName != null && customName.trim().isNotEmpty)
          'name': customName.trim(),
      },
      timeout: const Duration(seconds: 60),
    );
    final imported = PromptPresetModel.fromJson(
      resp['preset'] as Map<String, dynamic>,
    );
    state = state.copyWith(presets: [...state.presets, imported]);
    return imported;
  }

  /// 为指定预设单独导入 SillyTavern 正则 JSON（支持单条 regex-*.json 或批量正则数组）
  Future<({PromptPresetModel preset, int importedCount, bool clonedFromOfficial})>
      importRegexJson(
    String presetId,
    String rawJson, {
    bool replace = false,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      final decoded = jsonDecode(rawJson);
      final incoming = <Map<String, dynamic>>[];
      if (decoded is List) {
        for (final item in decoded.whereType<Map>()) {
          if (item['findRegex'] is String) {
            incoming.add(Map<String, dynamic>.from(item));
          }
        }
      } else if (decoded is Map) {
        if (decoded['findRegex'] is String) {
          incoming.add(Map<String, dynamic>.from(decoded));
        } else if (decoded['regex_scripts'] is List) {
          for (final item in (decoded['regex_scripts'] as List).whereType<Map>()) {
            incoming.add(Map<String, dynamic>.from(item));
          }
        }
      }
      if (incoming.isEmpty) {
        throw Exception('未在 JSON 中找到有效的 SillyTavern 正则脚本（需包含 findRegex）');
      }
      final target = state.presets.firstWhere((p) => p.id == presetId);
      final merged = [
        if (!replace) ...target.sampling.regexScripts,
        ...incoming,
      ];
      final updated = target.copyWith(
        id: target.isOfficial
            ? 'pst_local_${DateTime.now().millisecondsSinceEpoch}'
            : target.id,
        name: target.isOfficial ? '${target.name}（含自定义正则）' : target.name,
        isOfficial: false,
        sampling: target.sampling.copyWith(regexScripts: merged),
      );
      if (target.isOfficial) {
        state = state.copyWith(presets: [...state.presets, updated]);
      } else {
        state = state.copyWith(
          presets: [
            for (final p in state.presets) p.id == updated.id ? updated : p,
          ],
        );
      }
      return (
        preset: updated,
        importedCount: incoming.length,
        clonedFromOfficial: target.isOfficial,
      );
    }

    final resp = await TavernApiClient.instance.postJson(
      '/api/presets/$presetId/import-regex',
      {
        'rawJson': rawJson,
        'replace': replace,
      },
      timeout: const Duration(seconds: 60),
    );
    final updated = PromptPresetModel.fromJson(
      resp['preset'] as Map<String, dynamic>,
    );
    final cloned = resp['clonedFromOfficial'] == true;
    final count = (resp['importedCount'] as num?)?.toInt() ?? 0;
    if (cloned) {
      state = state.copyWith(presets: [...state.presets, updated]);
    } else {
      state = state.copyWith(
        presets: [
          for (final p in state.presets) p.id == updated.id ? updated : p,
        ],
      );
    }
    return (
      preset: updated,
      importedCount: count,
      clonedFromOfficial: cloned,
    );
  }

  Future<void> deletePreset(String presetId) async {
    String? nextDefault;
    if (TavernApiClient.instance.hasToken) {
      final res =
          await TavernApiClient.instance.deleteJson('/api/presets/$presetId');
      final srv = (res['defaultPresetId'] ?? '').toString().trim();
      if (srv.isNotEmpty) nextDefault = srv;
    }
    final remaining = state.presets.where((p) => p.id != presetId).toList();
    final fallbackDefault = state.defaultPresetId == presetId
        ? (nextDefault ?? 'preset_default')
        : (nextDefault ?? state.defaultPresetId);
    state = state.copyWith(
      presets: remaining,
      defaultPresetId: fallbackDefault,
    );
    unawaited(_saveLocalDefaultPreset(fallbackDefault));
  }

  Future<String> exportPresetJson(PromptPresetModel preset) async {
    if (TavernApiClient.instance.hasToken) {
      final resp = await TavernApiClient.instance.getJson(
        '/api/presets/${preset.id}/export',
      );
      final txt = resp['exportJson']?.toString();
      if (txt != null && txt.isNotEmpty) return txt;
    }
    return const JsonEncoder.withIndent('  ').convert({
      'preset_name': preset.name,
      'description': preset.description,
      'sampling': preset.sampling.toJson(),
      'prompts': preset.prompts.map((e) => e.toJson()).toList(),
    });
  }
}

final presetLibraryProvider =
    StateNotifierProvider<PresetLibraryController, PresetLibraryState>(
  (ref) => PresetLibraryController(),
);
