import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/tavern_api_client.dart';
import '../domain/tavern_plugin.dart';

@immutable
class PluginCenterState {
  const PluginCenterState({
    this.plugins = const [],
    this.library = const [],
    this.templates = const [],
    this.slashCommands = const [],
    this.activeModel = '',
    this.loading = false,
    this.error,
  });

  final List<TavernPluginModel> plugins;
  final List<SharedPluginLibraryItem> library;
  final List<PluginTemplateInfo> templates;
  final List<PluginSlashCommand> slashCommands;
  final String activeModel;
  final bool loading;
  final String? error;

  int get enabledCount => plugins.where((p) => p.isEnabled).length;

  PluginCenterState copyWith({
    List<TavernPluginModel>? plugins,
    List<SharedPluginLibraryItem>? library,
    List<PluginTemplateInfo>? templates,
    List<PluginSlashCommand>? slashCommands,
    String? activeModel,
    bool? loading,
    String? error,
    bool clearError = false,
  }) {
    return PluginCenterState(
      plugins: plugins ?? this.plugins,
      library: library ?? this.library,
      templates: templates ?? this.templates,
      slashCommands: slashCommands ?? this.slashCommands,
      activeModel: activeModel ?? this.activeModel,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class PluginCenterNotifier extends Notifier<PluginCenterState> {
  bool _syncInFlight = false;
  DateTime? _lastSilentSyncAt;

  @override
  PluginCenterState build() => const PluginCenterState();

  void reset() {
    _syncInFlight = false;
    _lastSilentSyncAt = null;
    state = const PluginCenterState();
  }

  Future<void> syncFromServerSilent() => _syncInternal(silent: true);

  Future<void> syncFromServer() => _syncInternal(silent: false);

  Future<void> _syncInternal({required bool silent}) async {
    if (!TavernApiClient.instance.hasToken) return;
    if (silent) {
      if (_syncInFlight) return;
      final last = _lastSilentSyncAt;
      if (last != null &&
          DateTime.now().difference(last) < const Duration(milliseconds: 1500)) {
        return;
      }
      _lastSilentSyncAt = DateTime.now();
    }
    _syncInFlight = true;
    if (!silent) {
      state = state.copyWith(loading: true, clearError: true);
    }
    try {
      final res = await TavernApiClient.instance.getJson('/api/plugins');
      final rawPlugins = res['plugins'];
      final rawLibrary = res['library'];
      final rawTemplates = res['templates'];
      final rawCmds = res['slashCommands'];
      state = state.copyWith(
        loading: false,
        activeModel: (res['activeModel'] ?? '').toString(),
        plugins: rawPlugins is List
            ? rawPlugins
                .whereType<Map<String, dynamic>>()
                .map(TavernPluginModel.fromJson)
                .toList()
            : const [],
        library: rawLibrary is List
            ? rawLibrary
                .whereType<Map<String, dynamic>>()
                .map(SharedPluginLibraryItem.fromJson)
                .toList()
            : const [],
        templates: rawTemplates is List
            ? rawTemplates
                .whereType<Map<String, dynamic>>()
                .map(PluginTemplateInfo.fromJson)
                .toList()
            : const [],
        slashCommands: rawCmds is List
            ? rawCmds
                .whereType<Map<String, dynamic>>()
                .map(PluginSlashCommand.fromJson)
                .toList()
            : const [],
      );
    } catch (e) {
      if (!silent) {
        state = state.copyWith(loading: false, error: e.toString());
      }
    } finally {
      _syncInFlight = false;
    }
  }

  Future<({TavernPluginModel plugin, bool deduplicatedInLibrary})>
      installFromUrlDetailed(String url) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/plugins/install-url',
      {'url': url.trim()},
      timeout: const Duration(seconds: 90),
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('服务器未返回有效的插件信息');
    }
    final installed = TavernPluginModel.fromJson(raw);
    await syncFromServer();
    return (
      plugin: installed,
      deduplicatedInLibrary: res['deduplicatedInLibrary'] == true,
    );
  }

  Future<TavernPluginModel> installFromUrl(String url) async {
    final res = await installFromUrlDetailed(url);
    return res.plugin;
  }

  Future<
      ({
        TavernPluginModel plugin,
        bool mergedIntoPlugin,
        String? mergedPluginName,
        bool deduplicatedInLibrary,
      })> installFromFileDetailed(
    Uint8List bytes, {
    required String filename,
  }) async {
    final res = await TavernApiClient.instance.installPluginFileBytes(
      bytes,
      filename: filename,
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('服务器未返回有效的插件信息');
    }
    final installed = TavernPluginModel.fromJson(raw);
    await syncFromServer();
    return (
      plugin: installed,
      mergedIntoPlugin: res['mergedIntoPlugin'] == true,
      mergedPluginName: res['mergedPluginName']?.toString(),
      deduplicatedInLibrary: res['deduplicatedInLibrary'] == true,
    );
  }

  Future<({TavernPluginModel plugin, bool alreadyInstalled})> installFromLibrary(
    String packageId,
  ) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/plugins/library/$packageId/install',
      const {},
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('从插件库安装失败');
    }
    final installed = TavernPluginModel.fromJson(raw);
    await syncFromServer();
    return (
      plugin: installed,
      alreadyInstalled: res['alreadyInstalled'] == true,
    );
  }

  Future<void> deleteFromLibrary(String packageId) async {
    await TavernApiClient.instance.deleteJson('/api/plugins/library/$packageId');
    state = state.copyWith(
      library: state.library.where((e) => e.id != packageId).toList(),
    );
    await syncFromServer();
  }

  Future<TavernPluginModel> installFromFile(
    Uint8List bytes, {
    required String filename,
  }) async {
    final res = await installFromFileDetailed(bytes, filename: filename);
    return res.plugin;
  }

  Future<TavernPluginModel> importSettingsBackup(
    String pluginId, {
    String? rawJson,
    Map<String, dynamic>? settings,
    bool merge = true,
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/plugins/$pluginId/import-settings',
      {
        if (rawJson != null) 'rawJson': rawJson,
        if (settings != null) 'settings': settings,
        'merge': merge,
      },
      timeout: const Duration(seconds: 40),
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('导入插件配置失败');
    }
    final updated = TavernPluginModel.fromJson(raw);
    await syncFromServer();
    return updated;
  }

  Future<({String filename, String exportJson})> exportSettingsBackup(
    String pluginId,
  ) async {
    final res = await TavernApiClient.instance.getJson(
      '/api/plugins/$pluginId/export-settings',
    );
    return (
      filename: (res['filename'] ?? 'plugin-settings.json').toString(),
      exportJson: (res['exportJson'] ?? '{}').toString(),
    );
  }

  Future<TavernPluginModel> installTemplate(String templateId) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/plugins/install-template',
      {'templateId': templateId},
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('模板安装失败');
    }
    final installed = TavernPluginModel.fromJson(raw);
    await syncFromServer();
    return installed;
  }

  Future<TavernPluginModel> fetchDetail(String pluginId) async {
    final res = await TavernApiClient.instance.getJson('/api/plugins/$pluginId');
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('无法加载插件详情');
    }
    final detail = TavernPluginModel.fromJson(raw);
    state = state.copyWith(
      activeModel: (res['activeModel'] ?? state.activeModel).toString(),
      plugins: state.plugins
          .map((p) => p.id == detail.id ? detail : p)
          .toList(),
    );
    return detail;
  }

  Future<TavernPluginModel> togglePlugin(String pluginId, bool enabled) async {
    return updatePlugin(pluginId, isEnabled: enabled);
  }

  Future<TavernPluginModel> updatePlugin(
    String pluginId, {
    bool? isEnabled,
    int? loadOrder,
    String? name,
    Map<String, dynamic>? settings,
    PluginHooksConfig? hooks,
    bool clearLogs = false,
  }) async {
    final res = await TavernApiClient.instance.patchJson(
      '/api/plugins/$pluginId',
      {
        if (isEnabled != null) 'isEnabled': isEnabled,
        if (loadOrder != null) 'loadOrder': loadOrder,
        if (name != null) 'name': name,
        if (settings != null) 'settings': settings,
        if (hooks != null) 'hooks': hooks.toJson(),
        if (clearLogs) 'clearLogs': true,
      },
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('插件配置保存失败');
    }
    final updated = TavernPluginModel.fromJson(raw);
    state = state.copyWith(
      plugins: state.plugins
          .map((p) => p.id == updated.id ? updated : p)
          .toList(),
    );
    // 同步刷新斜杠指令与列表状态
    await syncFromServer();
    return updated;
  }

  Future<({bool updated, String message, TavernPluginModel plugin})>
      checkRemoteUpdate(String pluginId) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/plugins/$pluginId/check-update',
      const {},
      timeout: const Duration(seconds: 90),
    );
    final raw = res['plugin'];
    if (raw is! Map<String, dynamic>) {
      throw const ApiException('检查更新返回异常');
    }
    final updated = TavernPluginModel.fromJson(raw);
    await syncFromServer();
    return (
      updated: res['updated'] == true,
      message: (res['message'] ?? '检查完成').toString(),
      plugin: updated,
    );
  }

  Future<void> uninstallPlugin(String pluginId) async {
    await TavernApiClient.instance.deleteJson('/api/plugins/$pluginId');
    state = state.copyWith(
      plugins: state.plugins.where((p) => p.id != pluginId).toList(),
    );
    await syncFromServer();
  }
}

final pluginCenterProvider =
    NotifierProvider<PluginCenterNotifier, PluginCenterState>(
  PluginCenterNotifier.new,
);
