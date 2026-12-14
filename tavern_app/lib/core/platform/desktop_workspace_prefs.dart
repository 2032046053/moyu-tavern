import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../features/auth/presentation/auth_controller.dart';
import '../network/tavern_api_client.dart';
import 'desktop_window_helper.dart';

/// 桌面端大厅视图密度模式
enum DesktopHallViewMode {
  /// 剧场宽幅画廊（顶部通透大舞台 + 宽幅呼吸感海报墙）
  cinema('cinema', '剧场宽幅'),

  /// 精装海报墙（均衡多列 3:4 精装卡片）
  poster('poster', '精装海报'),

  /// 紧凑高密度画廊（同屏展示更多角色卡）
  compact('compact', '紧凑陈列');

  const DesktopHallViewMode(this.id, this.label);
  final String id;
  final String label;

  static DesktopHallViewMode fromId(String? raw) {
    for (final v in values) {
      if (v.id == raw) return v;
    }
    return DesktopHallViewMode.cinema;
  }
}

/// 桌面端大厅角色排序方式
enum DesktopHallSortMode {
  pinnedRecent('pinned_recent', '星标与最近'),
  newest('newest', '最新入驻'),
  name('name', '名称排序');

  const DesktopHallSortMode(this.id, this.label);
  final String id;
  final String label;

  static DesktopHallSortMode fromId(String? raw) {
    for (final v in values) {
      if (v.id == raw) return v;
    }
    return DesktopHallSortMode.pinnedRecent;
  }
}

/// 桌面端大厅媒介筛选维度
enum DesktopMediaFilter {
  all('all', '全部媒介'),
  dynamicOnly('dynamic', '动态立绘'),
  staticOnly('static', '静态立绘');

  const DesktopMediaFilter(this.id, this.label);
  final String id;
  final String label;

  static DesktopMediaFilter fromId(String? raw) {
    for (final v in values) {
      if (v.id == raw) return v;
    }
    return DesktopMediaFilter.all;
  }
}

/// 桌面端 GPU 标准特效档位
enum DesktopFxProfile {
  cinematic('cinematic', '影院满血'),
  balanced('balanced', '平衡流畅'),
  calm('calm', '静谧专注');

  const DesktopFxProfile(this.id, this.label);
  final String id;
  final String label;

  static DesktopFxProfile fromId(String? raw) {
    for (final v in values) {
      if (v.id == raw) return v;
    }
    return DesktopFxProfile.cinematic;
  }
}

/// Windows 桌面端专属工作台云同步偏好（与后端 `/api/auth/desktop-prefs` 100% 字段对齐）
@immutable
class DesktopWorkspacePrefs {
  const DesktopWorkspacePrefs({
    this.pinnedCharacterIds = const <String>[],
    this.recentCharacterIds = const <String>[],
    this.hallViewMode = DesktopHallViewMode.cinema,
    this.hallSortMode = DesktopHallSortMode.pinnedRecent,
    this.mediaFilter = DesktopMediaFilter.all,
    this.spotlightOpen = true,
    this.railCollapsed = false,
    this.fxProfile = DesktopFxProfile.cinematic,
    this.windowAlwaysOnTop = false,
    this.closeToTray = false,
    this.bossKeyEnabled = true,
    this.bossKeyCombo = 'alt+grave',
  });

  final List<String> pinnedCharacterIds;
  final List<String> recentCharacterIds;
  final DesktopHallViewMode hallViewMode;
  final DesktopHallSortMode hallSortMode;
  final DesktopMediaFilter mediaFilter;
  final bool spotlightOpen;
  final bool railCollapsed;
  final DesktopFxProfile fxProfile;
  final bool windowAlwaysOnTop;
  final bool closeToTray;
  final bool bossKeyEnabled;
  final String bossKeyCombo;

  bool isPinned(String characterId) => pinnedCharacterIds.contains(characterId);

  static List<String> _cleanIdList(dynamic raw, int maxLen) {
    if (raw is! List) return const <String>[];
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      final s = item?.toString().trim() ?? '';
      if (s.isEmpty || seen.contains(s)) continue;
      seen.add(s);
      out.add(s);
      if (out.length >= maxLen) break;
    }
    return out;
  }

  factory DesktopWorkspacePrefs.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) {
      return const DesktopWorkspacePrefs();
    }
    return DesktopWorkspacePrefs(
      pinnedCharacterIds: _cleanIdList(json['pinnedCharacterIds'], 60),
      recentCharacterIds: _cleanIdList(json['recentCharacterIds'], 24),
      hallViewMode:
          DesktopHallViewMode.fromId(json['hallViewMode']?.toString()),
      hallSortMode:
          DesktopHallSortMode.fromId(json['hallSortMode']?.toString()),
      mediaFilter: DesktopMediaFilter.fromId(json['mediaFilter']?.toString()),
      spotlightOpen:
          json['spotlightOpen'] is bool ? json['spotlightOpen'] as bool : true,
      railCollapsed:
          json['railCollapsed'] is bool ? json['railCollapsed'] as bool : false,
      fxProfile: DesktopFxProfile.fromId(json['fxProfile']?.toString()),
      windowAlwaysOnTop: json['windowAlwaysOnTop'] is bool
          ? json['windowAlwaysOnTop'] as bool
          : false,
      closeToTray:
          json['closeToTray'] is bool ? json['closeToTray'] as bool : false,
      bossKeyEnabled: json['bossKeyEnabled'] is bool
          ? json['bossKeyEnabled'] as bool
          : true,
      bossKeyCombo: const {'alt+grave', 'ctrl+shift+h', 'alt+q'}
              .contains(json['bossKeyCombo']?.toString())
          ? json['bossKeyCombo'].toString()
          : 'alt+grave',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'pinnedCharacterIds': pinnedCharacterIds,
        'recentCharacterIds': recentCharacterIds,
        'hallViewMode': hallViewMode.id,
        'hallSortMode': hallSortMode.id,
        'mediaFilter': mediaFilter.id,
        'spotlightOpen': spotlightOpen,
        'railCollapsed': railCollapsed,
        'fxProfile': fxProfile.id,
        'windowAlwaysOnTop': windowAlwaysOnTop,
        'closeToTray': closeToTray,
        'bossKeyEnabled': bossKeyEnabled,
        'bossKeyCombo': bossKeyCombo,
      };

  DesktopWorkspacePrefs copyWith({
    List<String>? pinnedCharacterIds,
    List<String>? recentCharacterIds,
    DesktopHallViewMode? hallViewMode,
    DesktopHallSortMode? hallSortMode,
    DesktopMediaFilter? mediaFilter,
    bool? spotlightOpen,
    bool? railCollapsed,
    DesktopFxProfile? fxProfile,
    bool? windowAlwaysOnTop,
    bool? closeToTray,
    bool? bossKeyEnabled,
    String? bossKeyCombo,
  }) {
    return DesktopWorkspacePrefs(
      pinnedCharacterIds: pinnedCharacterIds ?? this.pinnedCharacterIds,
      recentCharacterIds: recentCharacterIds ?? this.recentCharacterIds,
      hallViewMode: hallViewMode ?? this.hallViewMode,
      hallSortMode: hallSortMode ?? this.hallSortMode,
      mediaFilter: mediaFilter ?? this.mediaFilter,
      spotlightOpen: spotlightOpen ?? this.spotlightOpen,
      railCollapsed: railCollapsed ?? this.railCollapsed,
      fxProfile: fxProfile ?? this.fxProfile,
      windowAlwaysOnTop: windowAlwaysOnTop ?? this.windowAlwaysOnTop,
      closeToTray: closeToTray ?? this.closeToTray,
      bossKeyEnabled: bossKeyEnabled ?? this.bossKeyEnabled,
      bossKeyCombo: bossKeyCombo ?? this.bossKeyCombo,
    );
  }
}

const String _kDesktopWorkspacePrefsStorageKey = 'moyu_desktop_workspace_prefs_v2';

final desktopWorkspacePrefsProvider =
    NotifierProvider<DesktopWorkspacePrefsController, DesktopWorkspacePrefs>(
  DesktopWorkspacePrefsController.new,
);

class DesktopWorkspacePrefsController extends Notifier<DesktopWorkspacePrefs> {
  bool _disposed = false;
  Timer? _syncDebounce;
  final Map<String, dynamic> _pendingPatch = <String, dynamic>{};

  @override
  DesktopWorkspacePrefs build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _syncDebounce?.cancel();
      _syncDebounce = null;
    });

    // 监听账号登录切换，自动同步云端桌面工作台偏好
    ref.listen<AuthState>(authControllerProvider, (prev, next) {
      if (next.isAuthenticated && prev?.user?.id != next.user?.id) {
        unawaited(syncFromServer());
      }
    });

    unawaited(_hydrateLocalAndCloud());
    return const DesktopWorkspacePrefs();
  }

  Future<void> _hydrateLocalAndCloud() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kDesktopWorkspacePrefsStorageKey);
      if (raw != null && raw.trim().isNotEmpty && !_disposed) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          state = DesktopWorkspacePrefs.fromJson(decoded);
          if (isWindowsDesktopApp) {
            if (state.windowAlwaysOnTop) {
              unawaited(setDesktopAlwaysOnTop(true));
            }
            unawaited(setDesktopCloseToTray(state.closeToTray));
            unawaited(setDesktopBossKey(
              enabled: state.bossKeyEnabled,
              combo: state.bossKeyCombo,
            ));
          }
        }
      }
    } catch (_) {}

    if (!_disposed && ref.read(authControllerProvider).isAuthenticated) {
      await syncFromServer();
    }
  }

  Future<void> syncFromServer() async {
    if (_disposed) return;
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final data =
          await TavernApiClient.instance.getJson('/api/auth/desktop-prefs');
      if (_disposed) return;
      final map = data['desktopPrefs'];
      if (map is Map<String, dynamic>) {
        final parsed = DesktopWorkspacePrefs.fromJson(map);
        state = parsed;
        unawaited(_persistLocal(parsed));
        if (isWindowsDesktopApp) {
          unawaited(setDesktopAlwaysOnTop(parsed.windowAlwaysOnTop));
          unawaited(setDesktopCloseToTray(parsed.closeToTray));
          unawaited(setDesktopBossKey(
            enabled: parsed.bossKeyEnabled,
            combo: parsed.bossKeyCombo,
          ));
        }
      }
    } catch (_) {
      // 旧后端或离线时静默保持本地偏好，不干扰用户操作
    }
  }

  Future<void> _persistLocal(DesktopWorkspacePrefs next) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kDesktopWorkspacePrefsStorageKey,
        jsonEncode(next.toJson()),
      );
    } catch (_) {}
  }

  void _applyPatch(
    DesktopWorkspacePrefs next,
    Map<String, dynamic> patch,
  ) {
    state = next;
    unawaited(_persistLocal(next));
    _pendingPatch.addAll(patch);
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 350), _flushCloudPatch);
  }

  Future<void> _flushCloudPatch() async {
    if (_disposed || _pendingPatch.isEmpty) return;
    if (!TavernApiClient.instance.hasToken) {
      _pendingPatch.clear();
      return;
    }
    final payload = Map<String, dynamic>.from(_pendingPatch);
    _pendingPatch.clear();
    try {
      final res = await TavernApiClient.instance
          .patchJson('/api/auth/desktop-prefs', payload);
      if (_disposed) return;
      final map = res['desktopPrefs'];
      if (map is Map<String, dynamic>) {
        final synced = DesktopWorkspacePrefs.fromJson(map);
        state = synced;
        unawaited(_persistLocal(synced));
      }
    } catch (_) {
      // 网络抖动时已保存在本地缓存，静默兜底
    }
  }

  void togglePinCharacter(String characterId) {
    final clean = characterId.trim();
    if (clean.isEmpty) return;
    final list = List<String>.from(state.pinnedCharacterIds);
    if (list.contains(clean)) {
      list.remove(clean);
    } else {
      list.insert(0, clean);
      if (list.length > 60) {
        list.removeRange(60, list.length);
      }
    }
    _applyPatch(
      state.copyWith(pinnedCharacterIds: list),
      <String, dynamic>{'pinnedCharacterIds': list},
    );
  }

  void recordRecentCharacter(String characterId) {
    final clean = characterId.trim();
    if (clean.isEmpty) return;
    final list = List<String>.from(state.recentCharacterIds)..remove(clean);
    list.insert(0, clean);
    if (list.length > 24) {
      list.removeRange(24, list.length);
    }
    _applyPatch(
      state.copyWith(recentCharacterIds: list),
      <String, dynamic>{'recentCharacterIds': list},
    );
  }

  void setHallViewMode(DesktopHallViewMode mode) {
    if (state.hallViewMode == mode) return;
    _applyPatch(
      state.copyWith(hallViewMode: mode),
      <String, dynamic>{'hallViewMode': mode.id},
    );
  }

  void setHallSortMode(DesktopHallSortMode mode) {
    if (state.hallSortMode == mode) return;
    _applyPatch(
      state.copyWith(hallSortMode: mode),
      <String, dynamic>{'hallSortMode': mode.id},
    );
  }

  void setMediaFilter(DesktopMediaFilter filter) {
    if (state.mediaFilter == filter) return;
    _applyPatch(
      state.copyWith(mediaFilter: filter),
      <String, dynamic>{'mediaFilter': filter.id},
    );
  }

  void setSpotlightOpen(bool open) {
    if (state.spotlightOpen == open) return;
    _applyPatch(
      state.copyWith(spotlightOpen: open),
      <String, dynamic>{'spotlightOpen': open},
    );
  }

  void setRailCollapsed(bool collapsed) {
    if (state.railCollapsed == collapsed) return;
    _applyPatch(
      state.copyWith(railCollapsed: collapsed),
      <String, dynamic>{'railCollapsed': collapsed},
    );
  }

  void setFxProfile(DesktopFxProfile profile) {
    if (state.fxProfile == profile) return;
    _applyPatch(
      state.copyWith(fxProfile: profile),
      <String, dynamic>{'fxProfile': profile.id},
    );
  }

  void setWindowAlwaysOnTopPref(bool onTop) {
    if (state.windowAlwaysOnTop == onTop) return;
    _applyPatch(
      state.copyWith(windowAlwaysOnTop: onTop),
      <String, dynamic>{'windowAlwaysOnTop': onTop},
    );
  }

  void setCloseToTray(bool enabled) {
    if (state.closeToTray == enabled) return;
    unawaited(setDesktopCloseToTray(enabled));
    _applyPatch(
      state.copyWith(closeToTray: enabled),
      <String, dynamic>{'closeToTray': enabled},
    );
  }

  void setBossKey({bool? enabled, String? combo}) {
    final nextEnabled = enabled ?? state.bossKeyEnabled;
    final nextCombo = combo ?? state.bossKeyCombo;
    if (state.bossKeyEnabled == nextEnabled &&
        state.bossKeyCombo == nextCombo) {
      return;
    }
    unawaited(setDesktopBossKey(enabled: nextEnabled, combo: nextCombo));
    _applyPatch(
      state.copyWith(bossKeyEnabled: nextEnabled, bossKeyCombo: nextCombo),
      <String, dynamic>{
        'bossKeyEnabled': nextEnabled,
        'bossKeyCombo': nextCombo,
      },
    );
  }
}
