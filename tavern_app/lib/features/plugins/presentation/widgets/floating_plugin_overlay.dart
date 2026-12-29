import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/tavern_plugin.dart';
import '../plugin_controller.dart';
import '../plugin_detail_sheet.dart';
import 'plugin_sandbox_view.dart';

const _kBallMetaPrefsKey = 'moyu_plugin_ball_meta_v1';
const _kDockRelPosPrefsKey = 'moyu_plugin_dock_rel_pos_v1';
const _kOrbRelPosPrefsKey = 'moyu_plugin_orb_rel_pos_v1';

final Map<String, Uint8List> _decodedDataUriCache = <String, Uint8List>{};

Uint8List? _decodeBase64ImageUri(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (!trimmed.startsWith('data:image/')) return null;
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('data:image/svg+xml')) return null;
  final cached = _decodedDataUriCache[trimmed];
  if (cached != null) return cached;
  try {
    final uriData = UriData.parse(trimmed);
    final bytes = uriData.contentAsBytes();
    if (bytes.isEmpty) return null;
    if (_decodedDataUriCache.length >= 24) {
      _decodedDataUriCache.clear();
    }
    _decodedDataUriCache[trimmed] = bytes;
    return bytes;
  } catch (_) {
    return null;
  }
}

@immutable
class FloatingPluginState {
  const FloatingPluginState({
    this.activePluginId,
    this.expanded = false,
    this.dockHidden = false,
    this.largeWindow = false,
    this.ballMetaByPluginId = const <String, PluginFloatingBallMeta>{},
  });

  final String? activePluginId;
  final bool expanded;
  final bool dockHidden;
  final bool largeWindow;
  final Map<String, PluginFloatingBallMeta> ballMetaByPluginId;

  PluginFloatingBallMeta? ballMetaFor(String pluginId) =>
      ballMetaByPluginId[pluginId];

  FloatingPluginState copyWith({
    String? activePluginId,
    bool clearActivePlugin = false,
    bool? expanded,
    bool? dockHidden,
    bool? largeWindow,
    Map<String, PluginFloatingBallMeta>? ballMetaByPluginId,
  }) {
    return FloatingPluginState(
      activePluginId:
          clearActivePlugin ? null : (activePluginId ?? this.activePluginId),
      expanded: expanded ?? this.expanded,
      dockHidden: dockHidden ?? this.dockHidden,
      largeWindow: largeWindow ?? this.largeWindow,
      ballMetaByPluginId: ballMetaByPluginId ?? this.ballMetaByPluginId,
    );
  }
}

class FloatingPluginNotifier extends StateNotifier<FloatingPluginState> {
  FloatingPluginNotifier() : super(const FloatingPluginState()) {
    unawaited(_hydrateBallMeta());
  }

  Future<void> _hydrateBallMeta() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kBallMetaPrefsKey);
      if (raw == null || raw.trim().isEmpty || !mounted) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final hydrated = <String, PluginFloatingBallMeta>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          final meta = PluginFloatingBallMeta.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          if (meta.pluginId.isNotEmpty) {
            hydrated[meta.pluginId] = meta;
          }
        }
      }
      if (hydrated.isNotEmpty && mounted) {
        state = state.copyWith(
          ballMetaByPluginId: {...hydrated, ...state.ballMetaByPluginId},
        );
      }
    } catch (_) {}
  }

  void updateBallMeta(PluginFloatingBallMeta meta) {
    if (meta.pluginId.isEmpty || !mounted) return;
    final prev = state.ballMetaByPluginId[meta.pluginId];
    if (prev != null &&
        prev.iconUrl == meta.iconUrl &&
        prev.label == meta.label &&
        prev.bgColor == meta.bgColor &&
        prev.hasTrigger == meta.hasTrigger) {
      return;
    }
    final nextMap = Map<String, PluginFloatingBallMeta>.from(
      state.ballMetaByPluginId,
    )..[meta.pluginId] = meta;
    state = state.copyWith(ballMetaByPluginId: nextMap);
    unawaited(_persistBallMeta(nextMap));
  }

  Future<void> _persistBallMeta(
    Map<String, PluginFloatingBallMeta> map,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(
        map.map((k, v) => MapEntry(k, v.toJson())),
      );
      if (encoded.length <= 400000) {
        await prefs.setString(_kBallMetaPrefsKey, encoded);
      }
    } catch (_) {}
  }

  void openPlugin(String pluginId) {
    state = state.copyWith(
      activePluginId: pluginId,
      expanded: true,
      dockHidden: false,
    );
  }

  void toggleExpanded(String fallbackPluginId) {
    if (state.expanded) {
      state = state.copyWith(expanded: false);
    } else {
      state = state.copyWith(
        activePluginId: state.activePluginId ?? fallbackPluginId,
        expanded: true,
        dockHidden: false,
      );
    }
  }

  void minimize() {
    state = state.copyWith(expanded: false);
  }

  void close() {
    state = state.copyWith(expanded: false, clearActivePlugin: true);
  }

  void toggleLargeWindow() {
    state = state.copyWith(largeWindow: !state.largeWindow);
  }

  void setDockHidden(bool hidden) {
    state = state.copyWith(
      dockHidden: hidden,
      expanded: hidden ? false : state.expanded,
    );
  }
}

final floatingPluginProvider =
    StateNotifierProvider<FloatingPluginNotifier, FloatingPluginState>(
  (ref) => FloatingPluginNotifier(),
);

/// 统一分发来自 SillyTavern / TavernHelper 沙盒的 `triggerSlash(...)` 指令到真实聊天室动作：
/// - `/send <text>`：直接发送消息
/// - `/setinput <text>`：填入聊天输入框
/// - `/echo <text>`：以 SnackBar 提示消息
/// - `/continue`：触发最新角色回复无缝续写
/// - `/new`：触发同一角色卡开启新聊天确认流
/// - `/trigger` 或 `/regen`：触发重生成上一条回复
/// - 其他文本：默认填入输入框，确保脚本自定义指令不丢弃
void dispatchPluginSandboxSlashCommand(
  String rawCommand, {
  required bool isGenerating,
  required Future<bool> Function(String text) onSend,
  required ValueChanged<String> onSetInput,
  required ValueChanged<String> onEcho,
  required VoidCallback onContinue,
  required VoidCallback onStartNewChat,
  required VoidCallback onRegenerate,
}) {
  final trimmed = rawCommand.trim();
  if (trimmed.isEmpty) return;

  final firstSpace = trimmed.indexOf(RegExp(r'\s'));
  final head = (firstSpace == -1 ? trimmed : trimmed.substring(0, firstSpace))
      .toLowerCase();
  final body =
      firstSpace == -1 ? '' : trimmed.substring(firstSpace + 1).trim();

  switch (head) {
    case '/send':
    case '/sendas':
      if (body.isNotEmpty && !isGenerating) {
        onSend(body);
      } else if (body.isNotEmpty) {
        onSetInput(body);
      }
      return;
    case '/setinput':
      onSetInput(body);
      return;
    case '/echo':
      if (body.isNotEmpty) onEcho(body);
      return;
    case '/continue':
    case '/cont':
      if (!isGenerating) onContinue();
      return;
    case '/new':
    case '/newchat':
      onStartNewChat();
      return;
    case '/trigger':
    case '/regen':
    case '/regenerate':
      if (!isGenerating) onRegenerate();
      return;
    default:
      onSetInput(trimmed);
      return;
  }
}

/// 聊天室内原生可拖拽「插件真实悬浮球 + 保活零销毁非模态浮窗」覆盖层
/// - 自动将沙盒脚本自带的悬浮球视觉（如双马尾插件的图标悬浮球）抬升直接悬浮在聊天窗口；
/// - 采用保活池（Offstage + IndexedStack + RepaintBoundary）：收起/重开/切插件均为 0ms 瞬开，绝不反复销毁重建 WebView2 / iframe；
/// - 拖拽采用 ValueNotifier 局部刷新 + 拖拽期指针护盾：60~120fps 顺滑跟手，彻底告别卡顿与 iframe 抢事件。
class FloatingPluginOverlay extends ConsumerStatefulWidget {
  const FloatingPluginOverlay({
    super.key,
    required this.characterId,
    this.chatRevision = 0,
    this.activePresetId = '',
    this.topClearance = 68,
    this.bottomClearance = 96,
    this.rightClearance = 12,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
    this.onDockToRightSidebar,
    this.rightDockedPluginIds = const <String>{},
  });

  final String characterId;
  final int chatRevision;
  final String activePresetId;
  final double topClearance;
  final double bottomClearance;
  final double rightClearance;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;
  /// 一键将当前插件状态栏停靠至右侧控制边栏（与工具箱切换）
  final ValueChanged<TavernPluginModel>? onDockToRightSidebar;
  /// 当前已收纳在右侧常驻状态栏里的插件 ID 集合（避免同插件双开预热与冗余悬浮药丸遮挡）
  final Set<String> rightDockedPluginIds;

  @override
  ConsumerState<FloatingPluginOverlay> createState() =>
      _FloatingPluginOverlayState();
}

class _FloatingPluginOverlayState extends ConsumerState<FloatingPluginOverlay> {
  final ValueNotifier<Offset?> _dockPosNotifier = ValueNotifier<Offset?>(null);
  final ValueNotifier<Offset?> _windowPosNotifier =
      ValueNotifier<Offset?>(null);
  final ValueNotifier<bool> _draggingWindowNotifier = ValueNotifier<bool>(false);
  final Map<String, ValueNotifier<Offset?>> _orbPosNotifiers =
      <String, ValueNotifier<Offset?>>{};
  final Map<String, Offset> _savedRelOrbPosById = <String, Offset>{};

  // 保活池：打开过的插件沙盒保持存活（最多保活 4 个），最小化或切换插件时 0ms 瞬开不卡顿
  final List<String> _warmedPluginIds = <String>[];
  final Map<String, int> _reloadNonceByPlugin = <String, int>{};
  Offset? _savedRelDockPos;
  Timer? _idlePrewarmTimer;
  bool _idlePrewarmScheduled = false;

  bool get _isWidgetTest {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Test');
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadSavedDockRelPos());
    unawaited(_loadSavedOrbRelPositions());
    Future.microtask(() {
      if (!mounted) return;
      final st = ref.read(pluginCenterProvider);
      if (st.plugins.isEmpty &&
          !st.loading &&
          TavernApiClient.instance.hasToken) {
        unawaited(
          ref.read(pluginCenterProvider.notifier).syncFromServerSilent(),
        );
      }
    });
  }

  @override
  void dispose() {
    _idlePrewarmTimer?.cancel();
    _dockPosNotifier.dispose();
    _windowPosNotifier.dispose();
    _draggingWindowNotifier.dispose();
    for (final n in _orbPosNotifiers.values) {
      n.dispose();
    }
    _orbPosNotifiers.clear();
    super.dispose();
  }

  ValueNotifier<Offset?> _orbNotifierFor(String pluginId) {
    return _orbPosNotifiers.putIfAbsent(
      pluginId,
      () => ValueNotifier<Offset?>(null),
    );
  }

  Future<void> _loadSavedOrbRelPositions() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kOrbRelPosPrefsKey);
      if (raw == null || raw.trim().isEmpty || !mounted) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final loaded = <String, Offset>{};
      for (final entry in decoded.entries) {
        final v = entry.value;
        if (v is List && v.length == 2) {
          final rx = (v[0] as num?)?.toDouble();
          final ry = (v[1] as num?)?.toDouble();
          if (rx != null &&
              ry != null &&
              rx >= 0 &&
              rx <= 1 &&
              ry >= 0 &&
              ry <= 1) {
            loaded[entry.key.toString()] = Offset(rx, ry);
          }
        }
      }
      if (loaded.isNotEmpty && mounted) {
        setState(() {
          _savedRelOrbPosById.addAll(loaded);
        });
      }
    } catch (_) {}
  }

  Future<void> _saveOrbRelPos(
    String pluginId,
    Offset pos,
    double maxW,
    double maxH,
  ) async {
    if (maxW <= 0 || maxH <= 0) return;
    final rx = (pos.dx / maxW).clamp(0.0, 1.0);
    final ry = (pos.dy / maxH).clamp(0.0, 1.0);
    _savedRelOrbPosById[pluginId] = Offset(rx, ry);
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(
        _savedRelOrbPosById.map(
          (k, v) => MapEntry(k, [
            double.parse(v.dx.toStringAsFixed(4)),
            double.parse(v.dy.toStringAsFixed(4)),
          ]),
        ),
      );
      await prefs.setString(_kOrbRelPosPrefsKey, encoded);
    } catch (_) {}
  }

  Future<void> _loadSavedDockRelPos() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kDockRelPosPrefsKey);
      if (raw == null || raw.isEmpty || !mounted) return;
      final parts = raw.split(',');
      if (parts.length != 2) return;
      final rx = double.tryParse(parts[0]);
      final ry = double.tryParse(parts[1]);
      if (rx != null && ry != null && rx >= 0 && rx <= 1 && ry >= 0 && ry <= 1) {
        if (mounted) setState(() => _savedRelDockPos = Offset(rx, ry));
      }
    } catch (_) {}
  }

  Future<void> _saveDockRelPos(Offset pos, double maxW, double maxH) async {
    if (maxW <= 0 || maxH <= 0) return;
    final rx = (pos.dx / maxW).clamp(0.0, 1.0);
    final ry = (pos.dy / maxH).clamp(0.0, 1.0);
    _savedRelDockPos = Offset(rx, ry);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kDockRelPosPrefsKey,
        '${rx.toStringAsFixed(4)},${ry.toStringAsFixed(4)}',
      );
    } catch (_) {}
  }

  String _resolveFloatingSandboxUrl(TavernPluginModel plugin, bool isDark) {
    final raw = plugin.sandboxUrl.trim();
    if (raw.isEmpty) return '';
    final base = raw.startsWith('http://') || raw.startsWith('https://')
        ? raw
        : '${TavernApiClient.instance.baseUrl}$raw';
    final sep = base.contains('?') ? '&' : '?';
    final charPart = widget.characterId.trim().isNotEmpty
        ? '&characterId=${Uri.encodeQueryComponent(widget.characterId.trim())}'
        : '';
    final nonce = _reloadNonceByPlugin[plugin.id] ?? 0;
    return '$base${sep}theme=${isDark ? "dark" : "light"}&floating=1$charPart&_r=$nonce';
  }

  void _ensureWarmed(String pluginId) {
    if (_warmedPluginIds.contains(pluginId)) return;
    if (_warmedPluginIds.length >= 4) {
      _warmedPluginIds.removeAt(0);
    }
    _warmedPluginIds.add(pluginId);
  }

  void _warmPluginSilently(String pluginId) {
    if (_isWidgetTest || !mounted || _warmedPluginIds.contains(pluginId)) {
      return;
    }
    setState(() {
      _ensureWarmed(pluginId);
    });
  }

  void _maybeScheduleIdlePrewarm(String primaryPluginId) {
    if (_isWidgetTest ||
        _idlePrewarmScheduled ||
        _warmedPluginIds.isNotEmpty ||
        !TavernApiClient.instance.hasToken) {
      return;
    }
    _idlePrewarmScheduled = true;
    _idlePrewarmTimer = Timer(const Duration(milliseconds: 1400), () {
      if (!mounted || _warmedPluginIds.isNotEmpty) return;
      _warmPluginSilently(primaryPluginId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final pluginState = ref.watch(pluginCenterProvider);
    final sandboxPlugins = pluginState.plugins
        .where(
          (p) => p.isEnabled && p.hasSandboxUi && p.sandboxUrl.trim().isNotEmpty,
        )
        .toList();
    final enabledIds = sandboxPlugins.map((p) => p.id).toSet();
    _warmedPluginIds.removeWhere((id) => !enabledIds.contains(id));

    if (sandboxPlugins.isEmpty) {
      return const SizedBox.shrink();
    }

    final floatState = ref.watch(floatingPluginProvider);
    if (floatState.dockHidden && !floatState.expanded) {
      return const SizedBox.shrink();
    }

    final floatCtrl = ref.read(floatingPluginProvider.notifier);
    final tokens = context.tavernTokens;
    final isDesktop = isDesktopTavernLayout(context);

    final dockedIds = widget.rightDockedPluginIds;
    if (dockedIds.isNotEmpty && !floatState.expanded) {
      // 已被右侧状态栏接管的插件，不重复保留第二个静默预热沙盒实例
      _warmedPluginIds.removeWhere(dockedIds.contains);
    }

    final activePlugin = sandboxPlugins.firstWhere(
      (p) => p.id == floatState.activePluginId,
      orElse: () => sandboxPlugins.first,
    );

    if (floatState.expanded) {
      _ensureWarmed(activePlugin.id);
    } else if (!dockedIds.contains(activePlugin.id)) {
      _maybeScheduleIdlePrewarm(activePlugin.id);
    }

    final liftedOrbPlugins = sandboxPlugins.where((p) {
      if (dockedIds.contains(p.id)) return false;
      final meta = floatState.ballMetaFor(p.id);
      return meta != null && meta.hasVisualIcon;
    }).toList();

    final hasOtherUndockedPlugins =
        sandboxPlugins.any((p) => !dockedIds.contains(p.id));
    final showDefaultFloatingPill =
        !floatState.expanded && (dockedIds.isEmpty || hasOtherUndockedPlugins);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final maxH = constraints.maxHeight;
        if (maxW <= 0 || maxH <= 0) return const SizedBox.shrink();

        final topMin = widget.topClearance.clamp(12.0, maxH * 0.3);
        final bottomMax =
            (maxH - widget.bottomClearance).clamp(topMin + 48.0, maxH - 12.0);

        const edgePad = 6.0;
        const pillW = 152.0;
        const pillH = 38.0;
        const orbSize = 44.0;
        final safePadding = MediaQuery.paddingOf(context);
        final safeTopPad = math.max(edgePad, safePadding.top + 4.0);
        final safeBottomPad = math.max(edgePad, safePadding.bottom + 4.0);
        final safeWinTopPad = math.max(8.0, safePadding.top + 4.0);
        final safeWinBottomPad = math.max(8.0, safePadding.bottom + 4.0);

        // 首次未拖拽出生点：严格避让顶栏、底部输入栏与右侧控制台，实现零遮挡首屏
        final effectiveRight = widget.rightClearance.clamp(
          8.0,
          math.max(8.0, maxW - pillW - 16.0),
        );
        final spawnMaxX = (maxW - pillW - effectiveRight).clamp(8.0, maxW);
        final spawnMaxY = (bottomMax - pillH).clamp(topMin, maxH);
        final defaultDockX = spawnMaxX;
        final defaultDockY = (bottomMax - pillH - 8).clamp(topMin, spawnMaxY);

        // 用户主动拖拽边界：桌面端全窗口自由停靠，移动端避开系统状态栏/底部导航栏防被吞没
        final fullMaxDockX = math.max(edgePad, maxW - pillW - edgePad);
        final fullMaxDockY = math.max(safeTopPad, maxH - pillH - safeBottomPad);
        final fullMaxOrbX = math.max(edgePad, maxW - orbSize - edgePad);
        final fullMaxOrbY = math.max(safeTopPad, maxH - orbSize - safeBottomPad);

        final winW = isDesktop
            ? (floatState.largeWindow ? 680.0 : 460.0).clamp(320.0, maxW - 24.0)
            : (maxW - 20.0).clamp(280.0, 460.0);
        final winH = isDesktop
            ? (floatState.largeWindow ? (maxH - topMin - 36.0) : 560.0)
                .clamp(320.0, maxH - topMin - 24.0)
            : ((maxH - topMin - 28.0) * (floatState.largeWindow ? 0.86 : 0.64))
                .clamp(280.0, maxH - topMin - 24.0);
        final defaultWinX = ((maxW - winW) / 2)
            .clamp(10.0, math.max(10.0, maxW - winW - 10.0))
            .toDouble();
        final defaultWinY = (topMin + 8.0)
            .clamp(8.0, math.max(8.0, maxH - winH - 12.0))
            .toDouble();

        final activeWarmedIndex = _warmedPluginIds.indexOf(activePlugin.id);

        return Stack(
          children: [
            // 1A. 主可拖拽悬浮胶囊（首次出生避让侧栏，拖拽后全窗口任意位置自由停靠，零重建拖拽）
            if (showDefaultFloatingPill)
              Positioned.fill(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ValueListenableBuilder<Offset?>(
                    valueListenable: _dockPosNotifier,
                    builder: (context, liveDockPos, _) {
                      final hasCustomPos =
                          liveDockPos != null || _savedRelDockPos != null;
                      final pos = hasCustomPos
                          ? Offset(
                              (liveDockPos?.dx ??
                                      (_savedRelDockPos!.dx * maxW))
                                  .clamp(edgePad, fullMaxDockX)
                                  .toDouble(),
                              (liveDockPos?.dy ??
                                      (_savedRelDockPos!.dy * maxH))
                                  .clamp(safeTopPad, fullMaxDockY)
                                  .toDouble(),
                            )
                          : Offset(defaultDockX, defaultDockY);
                      final activeMeta =
                          floatState.ballMetaFor(activePlugin.id);

                      return Transform.translate(
                        offset: pos,
                        child: RepaintBoundary(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: pillW),
                            child: MouseRegion(
                              cursor: SystemMouseCursors.grab,
                              onEnter: (_) =>
                                  _warmPluginSilently(activePlugin.id),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanUpdate: (details) {
                                  final cur = _dockPosNotifier.value ?? pos;
                                  _dockPosNotifier.value = Offset(
                                    (cur.dx + details.delta.dx)
                                        .clamp(edgePad, fullMaxDockX)
                                        .toDouble(),
                                    (cur.dy + details.delta.dy)
                                        .clamp(safeTopPad, fullMaxDockY)
                                        .toDouble(),
                                  );
                                },
                                onPanEnd: (_) {
                                  final endPos =
                                      _dockPosNotifier.value ?? pos;
                                  unawaited(
                                    _saveDockRelPos(endPos, maxW, maxH),
                                  );
                                },
                                child: Material(
                                  key: const Key('floating_plugin_dock_pill'),
                                  color: tokens.surfaceElevated
                                      .withOpacityCompat(
                                    tokens.isDark ? 0.92 : 0.96,
                                  ),
                                  elevation: 10,
                                  shadowColor:
                                      Colors.black.withOpacityCompat(0.32),
                                  shape: StadiumBorder(
                                    side: BorderSide(
                                      color: tokens.accent
                                          .withOpacityCompat(0.55),
                                      width: 1.1,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () =>
                                        floatCtrl.openPlugin(activePlugin.id),
                                    child: SizedBox(
                                      height: pillH,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 11,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                              width: 8,
                                              height: 8,
                                              decoration: const BoxDecoration(
                                                color: Color(0xFF10B981),
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            if (activeMeta != null &&
                                                activeMeta.hasVisualIcon)
                                              ClipOval(
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: _FloatingBallAvatar(
                                                    iconUrl:
                                                        activeMeta.iconUrl,
                                                    accent: tokens.accent,
                                                    size: 18,
                                                  ),
                                                ),
                                              )
                                            else
                                              Icon(
                                                Icons.widgets_rounded,
                                                size: 15,
                                                color: tokens.accent,
                                              ),
                                            const SizedBox(width: 5),
                                            ConstrainedBox(
                                              constraints:
                                                  const BoxConstraints(
                                                maxWidth: 90,
                                              ),
                                              child: Text(
                                                sandboxPlugins.length == 1
                                                    ? activePlugin.name
                                                    : '脚本浮窗 (${sandboxPlugins.length})',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: tokens.primaryText,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

            // 1B. 独立全屏自由拖拽的脚本真实图标悬浮球（如双马尾插件悬浮球，彻底脱离中间列限制，可拖到全窗口任意区域）
            if (!floatState.expanded)
              for (var orbIdx = 0;
                  orbIdx < math.min(3, liftedOrbPlugins.length);
                  orbIdx++)
                Builder(
                  builder: (context) {
                    final orbPlugin = liftedOrbPlugins[orbIdx];
                    final orbMeta = floatState.ballMetaFor(orbPlugin.id)!;
                    final orbNotifier = _orbNotifierFor(orbPlugin.id);
                    final savedRel = _savedRelOrbPosById[orbPlugin.id];
                    final defaultOrbX = (defaultDockX +
                            pillW -
                            orbSize -
                            orbIdx * (orbSize + 8.0))
                        .clamp(edgePad, fullMaxOrbX)
                        .toDouble();
                    final defaultOrbY = (defaultDockY - orbSize - 10.0)
                        .clamp(safeTopPad, fullMaxOrbY)
                        .toDouble();

                    return Positioned.fill(
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: ValueListenableBuilder<Offset?>(
                          valueListenable: orbNotifier,
                          builder: (context, liveOrbPos, _) {
                            final hasCustomOrbPos =
                                liveOrbPos != null || savedRel != null;
                            final orbPos = hasCustomOrbPos
                                ? Offset(
                                    (liveOrbPos?.dx ?? (savedRel!.dx * maxW))
                                        .clamp(edgePad, fullMaxOrbX)
                                        .toDouble(),
                                    (liveOrbPos?.dy ?? (savedRel!.dy * maxH))
                                        .clamp(safeTopPad, fullMaxOrbY)
                                        .toDouble(),
                                  )
                                : Offset(defaultOrbX, defaultOrbY);

                            return Transform.translate(
                              offset: orbPos,
                              child: RepaintBoundary(
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.grab,
                                  onEnter: (_) =>
                                      _warmPluginSilently(orbPlugin.id),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onPanUpdate: (details) {
                                      final cur = orbNotifier.value ?? orbPos;
                                      orbNotifier.value = Offset(
                                        (cur.dx + details.delta.dx)
                                            .clamp(edgePad, fullMaxOrbX)
                                            .toDouble(),
                                        (cur.dy + details.delta.dy)
                                            .clamp(safeTopPad, fullMaxOrbY)
                                            .toDouble(),
                                      );
                                    },
                                    onPanEnd: (_) {
                                      final endPos =
                                          orbNotifier.value ?? orbPos;
                                      unawaited(
                                        _saveOrbRelPos(
                                          orbPlugin.id,
                                          endPos,
                                          maxW,
                                          maxH,
                                        ),
                                      );
                                    },
                                    child: Tooltip(
                                      message:
                                          '${orbPlugin.name}（点击打开浮窗，可全屏自由拖拽）',
                                      child: Material(
                                        key: Key(
                                          'floating_plugin_orb_${orbPlugin.id}',
                                        ),
                                        color: tokens.surfaceElevated
                                            .withOpacityCompat(
                                          tokens.isDark ? 0.94 : 0.98,
                                        ),
                                        elevation: 10,
                                        shadowColor: Colors.black
                                            .withOpacityCompat(0.36),
                                        shape: CircleBorder(
                                          side: BorderSide(
                                            color: tokens.accent
                                                .withOpacityCompat(0.68),
                                            width: 1.5,
                                          ),
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: InkWell(
                                          onTap: () => floatCtrl
                                              .openPlugin(orbPlugin.id),
                                          child: SizedBox(
                                            width: orbSize,
                                            height: orbSize,
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                _FloatingBallAvatar(
                                                  iconUrl: orbMeta.iconUrl,
                                                  accent: tokens.accent,
                                                  size: orbSize,
                                                ),
                                                Positioned(
                                                  right: 3,
                                                  bottom: 3,
                                                  child: Container(
                                                    width: 9,
                                                    height: 9,
                                                    decoration: BoxDecoration(
                                                      color: const Color(
                                                        0xFF10B981,
                                                      ),
                                                      shape: BoxShape.circle,
                                                      border: Border.all(
                                                        color: tokens
                                                            .surfaceElevated,
                                                        width: 1.4,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    );
                  },
                ),

            // 2. 保活非模态脚本浮窗：收起时通过 Offstage 隐去但保留 WebView2/iframe 活实例，再点 0ms 瞬开不卡顿
            if (_warmedPluginIds.isNotEmpty)
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: !floatState.expanded,
                  child: Offstage(
                    offstage: !floatState.expanded,
                    child: TickerMode(
                      enabled: floatState.expanded,
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: ValueListenableBuilder<Offset?>(
                          valueListenable: _windowPosNotifier,
                          builder: (context, liveWinPos, child) {
                            final safeWinMaxX =
                                math.max(8.0, maxW - winW - 8.0);
                            final safeWinMaxY = math.max(
                              safeWinTopPad,
                              maxH - winH - safeWinBottomPad,
                            );
                            final winPos = Offset(
                              (liveWinPos?.dx ?? defaultWinX)
                                  .clamp(8.0, safeWinMaxX)
                                  .toDouble(),
                              (liveWinPos?.dy ?? defaultWinY)
                                  .clamp(safeWinTopPad, safeWinMaxY)
                                  .toDouble(),
                            );
                            return Transform.translate(
                              offset: winPos,
                              child: SizedBox(
                                width: winW,
                                height: winH,
                                child: child!,
                              ),
                            );
                          },
                          child: RepaintBoundary(
                            child: Material(
                        key: const Key('floating_plugin_window'),
                        color: tokens.surfaceElevated.withOpacityCompat(
                          tokens.isDark ? 0.97 : 0.99,
                        ),
                        elevation: 18,
                        shadowColor: Colors.black.withOpacityCompat(0.45),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                          side: BorderSide(
                            color: tokens.accent.withOpacityCompat(0.50),
                            width: 1.15,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            // 丝滑拖拽标题栏（拖拽时仅更新 ValueNotifier，零沙盒重建 + 指针护盾防 iframe/WebView2 丢事件）
                            GestureDetector(
                              onPanStart: (_) =>
                                  _draggingWindowNotifier.value = true,
                              onPanUpdate: (details) {
                                final safeWinMaxX =
                                    math.max(8.0, maxW - winW - 8.0);
                                final safeWinMaxY = math.max(
                                  safeWinTopPad,
                                  maxH - winH - safeWinBottomPad,
                                );
                                final cur = _windowPosNotifier.value ??
                                    Offset(defaultWinX, defaultWinY);
                                _windowPosNotifier.value = Offset(
                                  (cur.dx + details.delta.dx)
                                      .clamp(8.0, safeWinMaxX)
                                      .toDouble(),
                                  (cur.dy + details.delta.dy)
                                      .clamp(safeWinTopPad, safeWinMaxY)
                                      .toDouble(),
                                );
                              },
                              onPanEnd: (_) =>
                                  _draggingWindowNotifier.value = false,
                              onPanCancel: () =>
                                  _draggingWindowNotifier.value = false,
                              child: Container(
                                padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                                decoration: BoxDecoration(
                                  color: tokens.scaffoldBg.withOpacityCompat(
                                    0.75,
                                  ),
                                  border: Border(
                                    bottom: BorderSide(
                                      color: tokens.glassBorder,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.drag_indicator_rounded,
                                      size: 16,
                                      color: tokens.secondaryText,
                                    ),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        '${activePlugin.name} v${activePlugin.version}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.2,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                      IconButton(
                                        tooltip: '刷新当前脚本浮窗',
                                        visualDensity: VisualDensity.compact,
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(
                                          minWidth: 30,
                                          minHeight: 30,
                                        ),
                                        icon: const Icon(
                                          Icons.refresh_rounded,
                                          size: 16,
                                        ),
                                        onPressed: () {
                                          setState(() {
                                            _reloadNonceByPlugin[activePlugin.id] =
                                                (_reloadNonceByPlugin[
                                                        activePlugin.id] ??
                                                    0) +
                                                1;
                                          });
                                        },
                                      ),
                                      if (widget.onDockToRightSidebar != null)
                                        IconButton(
                                          key: const Key(
                                            'floating_plugin_dock_right_btn',
                                          ),
                                          tooltip: '停靠到右侧状态栏',
                                          visualDensity: VisualDensity.compact,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 30,
                                            minHeight: 30,
                                          ),
                                          icon: const Icon(
                                            Icons.view_sidebar_outlined,
                                            size: 16,
                                          ),
                                          onPressed: () {
                                            floatCtrl.minimize();
                                            widget.onDockToRightSidebar!(
                                              activePlugin,
                                            );
                                          },
                                        ),
                                    IconButton(
                                      tooltip: '完整规则与日志',
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 30,
                                        minHeight: 30,
                                      ),
                                      icon: const Icon(
                                        Icons.tune_rounded,
                                        size: 16,
                                      ),
                                      onPressed: () {
                                        floatCtrl.minimize();
                                        showPluginDetailDialog(
                                          context,
                                          plugin: activePlugin,
                                          activeCharacterId: widget.characterId,
                                        );
                                      },
                                    ),
                                    IconButton(
                                      tooltip: floatState.largeWindow
                                          ? '还原尺寸'
                                          : '放大浮窗',
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 30,
                                        minHeight: 30,
                                      ),
                                      icon: Icon(
                                        floatState.largeWindow
                                            ? Icons.close_fullscreen_rounded
                                            : Icons.open_in_full_rounded,
                                        size: 15.5,
                                      ),
                                      onPressed: floatCtrl.toggleLargeWindow,
                                    ),
                                    IconButton(
                                      key: const Key(
                                        'floating_plugin_minimize_btn',
                                      ),
                                      tooltip: '收起为悬浮球（后台保活秒开）',
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 30,
                                        minHeight: 30,
                                      ),
                                      icon: const Icon(
                                        Icons.remove_rounded,
                                        size: 17,
                                      ),
                                      onPressed: floatCtrl.minimize,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // 多脚本快速切换胶囊栏（IndexedStack 保活 0ms 秒切）
                            if (sandboxPlugins.length > 1)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  border: Border(
                                    bottom: BorderSide(
                                      color: tokens.glassBorder
                                          .withOpacityCompat(0.6),
                                    ),
                                  ),
                                ),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: sandboxPlugins.map((p) {
                                      final selected = p.id == activePlugin.id;
                                      final meta = floatState.ballMetaFor(p.id);
                                      return Padding(
                                        padding:
                                            const EdgeInsets.only(right: 6),
                                        child: ChoiceChip(
                                          avatar: (meta != null &&
                                                  meta.hasVisualIcon)
                                              ? ClipOval(
                                                  child: _FloatingBallAvatar(
                                                    iconUrl: meta.iconUrl,
                                                    accent: tokens.accent,
                                                    size: 18,
                                                  ),
                                                )
                                              : null,
                                          label: Text(
                                            p.name,
                                            style:
                                                const TextStyle(fontSize: 11.5),
                                          ),
                                          selected: selected,
                                          visualDensity: VisualDensity.compact,
                                          materialTapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          onSelected: (_) =>
                                              floatCtrl.openPlugin(p.id),
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                ),
                              ),
                            // 保活多插件沙盒池 + 拖拽期透明指针护盾
                            Expanded(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  IndexedStack(
                                    index: activeWarmedIndex < 0
                                        ? 0
                                        : activeWarmedIndex,
                                    children: _warmedPluginIds.map((pid) {
                                      final p = sandboxPlugins.firstWhere(
                                        (item) => item.id == pid,
                                        orElse: () => activePlugin,
                                      );
                                      final nonce =
                                          _reloadNonceByPlugin[p.id] ?? 0;
                                      return PluginSandboxView(
                                        key: ValueKey(
                                          'float_sb_${p.id}_$nonce',
                                        ),
                                        sandboxUrl: _resolveFloatingSandboxUrl(
                                          p,
                                          tokens.isDark,
                                        ),
                                        isVisible: floatState.expanded &&
                                            p.id == activePlugin.id,
                                        chatRevision: widget.chatRevision,
                                        activePresetId: widget.activePresetId,
                                        onStateSynced: () => ref
                                            .read(pluginCenterProvider.notifier)
                                            .syncFromServerSilent(),
                                        onSlashCommand: widget.onSlashCommand,
                                        onChatMutated: widget.onChatMutated,
                                        onPresetChanged: widget.onPresetChanged,
                                        onFloatingBallMeta:
                                            floatCtrl.updateBallMeta,
                                      );
                                    }).toList(),
                                  ),
                                  ValueListenableBuilder<bool>(
                                    valueListenable: _draggingWindowNotifier,
                                    builder: (_, isDragging, __) {
                                      if (!isDragging) {
                                        return const SizedBox.shrink();
                                      }
                                      return const MouseRegion(
                                        cursor: SystemMouseCursors.grabbing,
                                        child: ColoredBox(
                                          color: Colors.transparent,
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}

class _FloatingBallAvatar extends StatelessWidget {
  const _FloatingBallAvatar({
    required this.iconUrl,
    required this.accent,
    required this.size,
  });

  final String iconUrl;
  final Color accent;
  final double size;

  @override
  Widget build(BuildContext context) {
    final trimmed = iconUrl.trim();
    final memBytes = _decodeBase64ImageUri(trimmed);
    if (memBytes != null) {
      return Image.memory(
        memBytes,
        width: size,
        height: size,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _fallbackIcon(),
      );
    }
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return Image.network(
        trimmed,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _fallbackIcon(),
      );
    }
    return _fallbackIcon();
  }

  Widget _fallbackIcon() {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            accent.withOpacityCompat(0.28),
            accent.withOpacityCompat(0.12),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Icon(
        Icons.auto_awesome_rounded,
        size: (size * 0.48).clamp(12.0, 22.0),
        color: accent,
      ),
    );
  }
}
