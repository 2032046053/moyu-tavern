import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../domain/prompt_preset.dart';

@immutable
class PresetLibraryState {
  const PresetLibraryState({
    this.presets = const [],
    this.isLoading = false,
    this.error,
  });

  final List<PromptPresetModel> presets;
  final bool isLoading;
  final String? error;

  PresetLibraryState copyWith({
    List<PromptPresetModel>? presets,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return PresetLibraryState(
      presets: presets ?? this.presets,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class PresetLibraryController extends StateNotifier<PresetLibraryState> {
  PresetLibraryController()
      : super(PresetLibraryState(presets: PromptPresetModel.fallbackBuiltins())) {
    refresh();
  }

  Future<void> refresh() async {
    if (!TavernApiClient.instance.hasToken) {
      state = state.copyWith(
        presets: PromptPresetModel.fallbackBuiltins(),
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
      state = state.copyWith(
        presets: list.isNotEmpty ? list : PromptPresetModel.fallbackBuiltins(),
        isLoading: false,
      );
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

  Future<PromptPresetModel> importPresetJson(
    String rawJson, {
    String? customName,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      final local = PromptPresetModel(
        id: 'pst_local_${DateTime.now().millisecondsSinceEpoch}',
        name: (customName != null && customName.trim().isNotEmpty)
            ? customName.trim()
            : (decoded['preset_name']?.toString() ??
                decoded['name']?.toString() ??
                '导入预设'),
        description: decoded['description']?.toString() ?? '本地导入预设',
        isOfficial: false,
        sampling: PresetSampling.fromJson(
          decoded['sampling'] as Map<String, dynamic>? ?? decoded,
        ),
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
        'rawJson': rawJson,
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

  Future<void> deletePreset(String presetId) async {
    if (TavernApiClient.instance.hasToken) {
      await TavernApiClient.instance.deleteJson('/api/presets/$presetId');
    }
    state = state.copyWith(
      presets: state.presets.where((p) => p.id != presetId).toList(),
    );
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
