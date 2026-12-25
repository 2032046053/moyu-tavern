import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/tavern_plugin.dart';
import '../plugin_controller.dart';
import '../plugin_detail_sheet.dart';
import 'plugin_sandbox_view.dart';

@immutable
class FloatingPluginState {
  const FloatingPluginState({
    this.activePluginId,
    this.expanded = false,
    this.dockHidden = false,
    this.largeWindow = false,
  });

  final String? activePluginId;
  final bool expanded;
  final bool dockHidden;
  final bool largeWindow;

  FloatingPluginState copyWith({
    String? activePluginId,
    bool clearActivePlugin = false,
    bool? expanded,
    bool? dockHidden,
    bool? largeWindow,
  }) {
    return FloatingPluginState(
      activePluginId:
          clearActivePlugin ? null : (activePluginId ?? this.activePluginId),
      expanded: expanded ?? this.expanded,
      dockHidden: dockHidden ?? this.dockHidden,
      largeWindow: largeWindow ?? this.largeWindow,
    );
  }
}

class FloatingPluginNotifier extends StateNotifier<FloatingPluginState> {
  FloatingPluginNotifier() : super(const FloatingPluginState());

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
    state = state.copyWith(dockHidden: hidden, expanded: hidden ? false : state.expanded);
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

/// 聊天室内原生可拖拽「插件悬浮球 + 非模态脚本浮窗」覆盖层
/// - 只要启用了带 JS 沙盒 UI 的第三方脚本（如双马尾插件、泉此方设置、Ny八股去除器等），
///   即可在聊天室边缘显示紧凑可拖拽悬浮胶囊，轻点即以非模态浮窗展开脚本完整界面，
///   不遮挡聊天输入栏，也不打断正常对话阅读与发送！
class FloatingPluginOverlay extends ConsumerStatefulWidget {
  const FloatingPluginOverlay({
    super.key,
    required this.characterId,
    this.topClearance = 68,
    this.bottomClearance = 96,
    this.rightClearance = 12,
    this.onSlashCommand,
    this.onChatMutated,
    this.onPresetChanged,
  });

  final String characterId;
  final double topClearance;
  final double bottomClearance;
  final double rightClearance;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onChatMutated;
  final VoidCallback? onPresetChanged;

  @override
  ConsumerState<FloatingPluginOverlay> createState() =>
      _FloatingPluginOverlayState();
}

class _FloatingPluginOverlayState extends ConsumerState<FloatingPluginOverlay> {
  Offset? _dockPos;
  Offset? _windowPos;
  int _reloadNonce = 0;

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
    return '$base${sep}theme=${isDark ? "dark" : "light"}&floating=1$charPart&_r=$_reloadNonce';
  }

  @override
  Widget build(BuildContext context) {
    final pluginState = ref.watch(pluginCenterProvider);
    final sandboxPlugins = pluginState.plugins
        .where((p) => p.isEnabled && p.hasSandboxUi && p.sandboxUrl.trim().isNotEmpty)
        .toList();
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

    final activePlugin = sandboxPlugins.firstWhere(
      (p) => p.id == floatState.activePluginId,
      orElse: () => sandboxPlugins.first,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final maxH = constraints.maxHeight;
        if (maxW <= 0 || maxH <= 0) return const SizedBox.shrink();

        final topMin = widget.topClearance.clamp(12.0, maxH * 0.3);
        final bottomMax = (maxH - widget.bottomClearance).clamp(topMin + 48.0, maxH - 12.0);

        if (!floatState.expanded) {
          const pillW = 152.0;
          const pillH = 38.0;
          final effectiveRight = widget.rightClearance.clamp(8.0, math.max(8.0, maxW - pillW - 16.0));
          final safeMaxX = (maxW - pillW - 8.0).clamp(8.0, maxW);
          final defaultX = (maxW - pillW - effectiveRight).clamp(8.0, safeMaxX);
          final defaultY = (bottomMax - pillH - 8).clamp(topMin, (bottomMax - pillH).clamp(topMin, maxH));
          final pos = Offset(
            (_dockPos?.dx ?? defaultX).clamp(8.0, safeMaxX),
            (_dockPos?.dy ?? defaultY).clamp(topMin, (bottomMax - pillH).clamp(topMin, maxH)),
          );

          return Stack(
            children: [
              Positioned(
                left: pos.dx,
                top: pos.dy,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: pillW),
                  child: GestureDetector(
                  onPanUpdate: (details) {
                    setState(() {
                      _dockPos = Offset(
                        (pos.dx + details.delta.dx).clamp(8.0, (maxW - pillW - 8.0).clamp(8.0, maxW)),
                        (pos.dy + details.delta.dy).clamp(topMin, (bottomMax - pillH).clamp(topMin, maxH)),
                      );
                    });
                  },
                  child: Material(
                    key: const Key('floating_plugin_dock_pill'),
                    color: tokens.surfaceElevated.withOpacityCompat(tokens.isDark ? 0.92 : 0.96),
                    elevation: 10,
                    shadowColor: Colors.black.withOpacityCompat(0.32),
                    shape: StadiumBorder(
                      side: BorderSide(
                        color: tokens.accent.withOpacityCompat(0.55),
                        width: 1.1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => floatCtrl.openPlugin(activePlugin.id),
                      child: SizedBox(
                        height: pillH,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 11),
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
                              Icon(
                                Icons.widgets_rounded,
                                size: 15,
                                color: tokens.accent,
                              ),
                              const SizedBox(width: 5),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 90),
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
            ],
          );
        }

        // 展开态：非模态可拖拽浮窗（不阻塞聊天区滚屏与输入）
        final winW = isDesktop
            ? (floatState.largeWindow ? 680.0 : 460.0).clamp(320.0, maxW - 24.0)
            : (maxW - 20.0).clamp(280.0, 460.0);
        final winH = isDesktop
            ? (floatState.largeWindow ? (maxH - topMin - 36.0) : 560.0)
                .clamp(320.0, maxH - topMin - 24.0)
            : ((maxH - topMin - 28.0) * (floatState.largeWindow ? 0.86 : 0.64))
                .clamp(280.0, maxH - topMin - 24.0);

        final defaultWinX = ((maxW - winW) / 2).clamp(10.0, maxW - winW - 10.0);
        final defaultWinY = (topMin + 8.0).clamp(8.0, (maxH - winH - 12.0).clamp(8.0, maxH));
        final winPos = Offset(
          (_windowPos?.dx ?? defaultWinX).clamp(8.0, (maxW - winW - 8.0).clamp(8.0, maxW)),
          (_windowPos?.dy ?? defaultWinY).clamp(8.0, (maxH - winH - 8.0).clamp(8.0, maxH)),
        );
        final sandboxUrl = _resolveFloatingSandboxUrl(activePlugin, tokens.isDark);

        return Stack(
          children: [
            Positioned(
              left: winPos.dx,
              top: winPos.dy,
              width: winW,
              height: winH,
              child: Material(
                key: const Key('floating_plugin_window'),
                color: tokens.surfaceElevated.withOpacityCompat(tokens.isDark ? 0.97 : 0.99),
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
                    // 可拖拽标题栏
                    GestureDetector(
                      onPanUpdate: (details) {
                        setState(() {
                          _windowPos = Offset(
                            (winPos.dx + details.delta.dx)
                                .clamp(8.0, (maxW - winW - 8.0).clamp(8.0, maxW)),
                            (winPos.dy + details.delta.dy)
                                .clamp(8.0, (maxH - winH - 8.0).clamp(8.0, maxH)),
                          );
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                        decoration: BoxDecoration(
                          color: tokens.scaffoldBg.withOpacityCompat(0.75),
                          border: Border(
                            bottom: BorderSide(color: tokens.glassBorder),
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
                              tooltip: '刷新脚本浮窗',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              onPressed: () => setState(() => _reloadNonce++),
                            ),
                            IconButton(
                              tooltip: '完整规则与日志',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                              icon: const Icon(Icons.tune_rounded, size: 16),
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
                              tooltip: floatState.largeWindow ? '还原尺寸' : '放大浮窗',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                              icon: Icon(
                                floatState.largeWindow
                                    ? Icons.close_fullscreen_rounded
                                    : Icons.open_in_full_rounded,
                                size: 15.5,
                              ),
                              onPressed: floatCtrl.toggleLargeWindow,
                            ),
                            IconButton(
                              key: const Key('floating_plugin_minimize_btn'),
                              tooltip: '收起为悬浮球',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                              icon: const Icon(Icons.remove_rounded, size: 17),
                              onPressed: floatCtrl.minimize,
                            ),
                          ],
                        ),
                      ),
                    ),
                    // 多脚本快速切换胶囊栏
                    if (sandboxPlugins.length > 1)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: tokens.glassBorder.withOpacityCompat(0.6)),
                          ),
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: sandboxPlugins.map((p) {
                              final selected = p.id == activePlugin.id;
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(
                                    p.name,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                  selected: selected,
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (_) => floatCtrl.openPlugin(p.id),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    // 脚本原生沙盒 UI
                    Expanded(
                      child: PluginSandboxView(
                        key: ValueKey('float_sb_${activePlugin.id}_$_reloadNonce'),
                        sandboxUrl: sandboxUrl,
                        onStateSynced: () =>
                            ref.read(pluginCenterProvider.notifier).syncFromServer(),
                        onSlashCommand: widget.onSlashCommand,
                        onChatMutated: widget.onChatMutated,
                        onPresetChanged: widget.onPresetChanged,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
