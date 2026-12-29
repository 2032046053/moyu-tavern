import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../arcadia/presentation/arcadia_terminal_view.dart';
import '../../../plugins/domain/tavern_plugin.dart';
import '../../../plugins/presentation/plugin_controller.dart';
import '../../../plugins/presentation/plugin_detail_sheet.dart';
import '../../../plugins/presentation/widgets/floating_plugin_overlay.dart';
import '../../../plugins/presentation/widgets/plugin_sandbox_view.dart';
import '../../../plugins/presentation/widgets/task_hall_panel.dart';
import '../../../presets/presentation/preset_controller.dart';
import '../chat_controller.dart';
import 'card_status_hud_sheet.dart';

/// 在浅色主题下对过浅的主题色自动加深，确保文字、图标与数字徽章对比度清晰锐利
Color readableRightDockAccent(Color accent, bool isDark) {
  if (isDark) return accent;
  final hsl = HSLColor.fromColor(accent);
  if (hsl.lightness <= 0.44) return accent;
  return hsl.withLightness(0.42).withSaturation((hsl.saturation + 0.08).clamp(0.0, 1.0)).toColor();
}

/// 右侧控制栏视图模式：默认工具箱，可一键切换至停靠状态栏
enum RightDockTabMode { tools, status }

/// 全局右侧停靠栏当前激活页签（桌面常驻右翼与移动端右侧抽屉共用）
final rightDockModeProvider = StateProvider<RightDockTabMode>(
  (ref) => RightDockTabMode.tools,
);

/// 右侧停靠状态栏当前选中的状态源 ID
final rightDockSelectedSourceProvider = StateProvider<String?>(
  (ref) => null,
);

enum RightDockStatusSourceKind {
  cardHtmlWidget,
  cardScript,
  pluginSandbox,
  cardMvu,
}

/// 右侧停靠状态栏支持渲染的统一来源描述
@immutable
class RightDockStatusSource {
  const RightDockStatusSource({
    required this.id,
    required this.title,
    required this.badge,
    required this.kind,
    this.plugin,
    this.scriptId = '',
    this.defaultButtonName = '',
  });

  final String id;
  final String title;
  final String badge;
  final RightDockStatusSourceKind kind;
  final TavernPluginModel? plugin;
  final String scriptId;
  final String defaultButtonName;
}

bool _looksLikeStatusPlugin(TavernPluginModel p) {
  final text = '${p.name} ${p.slug} ${p.description}'.toLowerCase();
  return text.contains('状态栏') ||
      text.contains('状态') ||
      text.contains('监控') ||
      text.contains('aphrodite') ||
      text.contains('hud') ||
      text.contains('status') ||
      text.contains('panel');
}

/// 收集当前会话可在右侧边栏停靠展示的所有状态栏来源（角色卡状态栏 + 已启用沙盒插件 + MVU 数值）
List<RightDockStatusSource> collectRightDockStatusSources(
  List<TavernPluginModel> plugins,
  CardStatusBundle? cardStatusBundle,
) {
  final sources = <RightDockStatusSource>[];

  // 1. 角色卡自带 HTML 正则状态栏
  if (cardStatusBundle != null &&
      cardStatusBundle.hasHtmlWidget &&
      cardStatusBundle.sandboxBaseUrl.trim().isNotEmpty) {
    final title = cardStatusBundle.latestHtmlTitle.trim().isNotEmpty
        ? cardStatusBundle.latestHtmlTitle.trim()
        : '角色状态栏';
    sources.add(
      RightDockStatusSource(
        id: 'card_widget',
        title: title,
        badge: '卡片前端',
        kind: RightDockStatusSourceKind.cardHtmlWidget,
      ),
    );
  }

  // 2. 角色卡内嵌 tavern_helper 脚本（如角色自带状态面板脚本）
  if (cardStatusBundle != null &&
      cardStatusBundle.sandboxBaseUrl.trim().isNotEmpty) {
    for (final script in cardStatusBundle.scripts) {
      if (!script.enabled) continue;
      final defaultBtn = script.buttons.isNotEmpty ? script.buttons.first : '';
      sources.add(
        RightDockStatusSource(
          id: 'card_script:${script.id}',
          title: script.name.trim().isNotEmpty ? script.name.trim() : '角色脚本',
          badge: '卡片脚本',
          kind: RightDockStatusSourceKind.cardScript,
          scriptId: script.id,
          defaultButtonName: defaultBtn,
        ),
      );
    }
  }

  // 3. 已启用且带沙盒 UI 的插件/酒馆助手脚本包（状态栏类插件自动排在前面）
  final enabledSandboxPlugins = plugins
      .where(
        (p) => p.isEnabled && p.hasSandboxUi && p.sandboxUrl.trim().isNotEmpty,
      )
      .toList()
    ..sort((a, b) {
      final aStatus = _looksLikeStatusPlugin(a) ? 0 : 1;
      final bStatus = _looksLikeStatusPlugin(b) ? 0 : 1;
      if (aStatus != bStatus) return aStatus.compareTo(bStatus);
      return a.loadOrder.compareTo(b.loadOrder);
    });

  for (final plugin in enabledSandboxPlugins) {
    sources.add(
      RightDockStatusSource(
        id: 'plugin:${plugin.id}',
        title: plugin.name.trim().isNotEmpty ? plugin.name.trim() : plugin.slug,
        badge: '插件面板',
        kind: RightDockStatusSourceKind.pluginSandbox,
        plugin: plugin,
      ),
    );
  }

  // 4. 角色卡结构化 MVU 状态变量（纯原生紧凑视图）
  if (cardStatusBundle != null && cardStatusBundle.hasStructuredStats) {
    sources.add(
      const RightDockStatusSource(
        id: 'card_mvu',
        title: '角色数值',
        badge: 'MVU 变量',
        kind: RightDockStatusSourceKind.cardMvu,
      ),
    );
  }

  return sources;
}

/// 右侧控制栏顶部琉璃分段切换条：[ 工具箱 | 状态栏 (N) ]
class RightDockModeSwitcher extends StatelessWidget {
  const RightDockModeSwitcher({
    super.key,
    required this.mode,
    required this.statusCount,
    required this.accentColor,
    required this.onChanged,
  });

  final RightDockTabMode mode;
  final int statusCount;
  final Color accentColor;
  final ValueChanged<RightDockTabMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      key: const Key('right_dock_mode_switcher'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.isDark
            ? Colors.white.withOpacityCompat(0.06)
            : Colors.black.withOpacityCompat(0.05),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: tokens.glassBorder.withOpacityCompat(0.85),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _SegmentButton(
              buttonKey: const Key('right_dock_tab_tools'),
              selected: mode == RightDockTabMode.tools,
              accentColor: accentColor,
              icon: Icons.tune_rounded,
              label: '工具箱',
              onTap: () => onChanged(RightDockTabMode.tools),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _SegmentButton(
              buttonKey: const Key('right_dock_tab_status'),
              selected: mode == RightDockTabMode.status,
              accentColor: accentColor,
              icon: Icons.monitor_heart_outlined,
              label: '状态栏',
              badgeCount: statusCount,
              showLiveDot: true,
              onTap: () => onChanged(RightDockTabMode.status),
            ),
          ),
        ],
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  const _SegmentButton({
    required this.buttonKey,
    required this.selected,
    required this.accentColor,
    required this.icon,
    required this.label,
    required this.onTap,
    this.badgeCount = 0,
    this.showLiveDot = false,
  });

  final Key buttonKey;
  final bool selected;
  final Color accentColor;
  final IconData icon;
  final String label;
  final int badgeCount;
  final bool showLiveDot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final readableAccent = readableRightDockAccent(accentColor, tokens.isDark);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: buttonKey,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? readableAccent.withOpacityCompat(tokens.isDark ? 0.24 : 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? readableAccent.withOpacityCompat(tokens.isDark ? 0.48 : 0.42)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (showLiveDot) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? (tokens.isDark
                            ? const Color(0xFF34D399)
                            : const Color(0xFF059669))
                        : (tokens.isDark
                            ? const Color(0xFF34D399).withOpacityCompat(0.75)
                            : const Color(0xFF059669).withOpacityCompat(0.75)),
                  ),
                ),
                const SizedBox(width: 5),
              ] else ...[
                Icon(
                  icon,
                  size: 14,
                  color: selected ? readableAccent : tokens.secondaryText,
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? tokens.primaryText : tokens.secondaryText,
                  ),
                ),
              ),
              if (badgeCount > 0) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? readableAccent.withOpacityCompat(
                            tokens.isDark ? 0.28 : 0.18,
                          )
                        : tokens.primaryText.withOpacityCompat(0.10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: selected ? readableAccent : tokens.secondaryText,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 右侧停靠状态栏主容器：统一承载插件/酒馆助手状态栏与角色卡状态栏，支持多源切换与无重载保活
class RightDockStatusPanel extends ConsumerStatefulWidget {
  const RightDockStatusPanel({
    super.key,
    required this.characterId,
    required this.accentColor,
    required this.sources,
    required this.isPanelVisible,
    this.cardStatusBundle,
    this.onSlashCommand,
    this.onRefreshCardStatus,
    this.onOpenFullCardStatus,
    this.onCycleWidthPreset,
  });

  final String characterId;
  final Color accentColor;
  final List<RightDockStatusSource> sources;
  final bool isPanelVisible;
  final CardStatusBundle? cardStatusBundle;
  final ValueChanged<String>? onSlashCommand;
  final VoidCallback? onRefreshCardStatus;
  final VoidCallback? onOpenFullCardStatus;
  final VoidCallback? onCycleWidthPreset;

  @override
  ConsumerState<RightDockStatusPanel> createState() =>
      _RightDockStatusPanelState();
}

enum _DockOverlayMode { none, taskHall, arcadia }

class _RightDockStatusPanelState extends ConsumerState<RightDockStatusPanel> {
  final List<String> _mountedSourceIds = <String>[];
  final Map<String, int> _reloadNonceBySource = <String, int>{};
  final Map<String, PluginSandboxController> _sandboxControllers =
      <String, PluginSandboxController>{};
  _DockOverlayMode _overlayMode = _DockOverlayMode.none;
  int _arcadiaRefreshNonce = 0;
  String? _arcadiaPreferredTab;

  bool get _showTaskHall => _overlayMode == _DockOverlayMode.taskHall;
  bool get _showArcadia => _overlayMode == _DockOverlayMode.arcadia;

  void _onTaskAcceptedToArcadia() {
    if (!mounted) return;
    setState(() {
      _arcadiaPreferredTab = 'quests';
      _arcadiaRefreshNonce += 1;
      _overlayMode = _DockOverlayMode.arcadia;
    });
    unawaited(
      ref
          .read(chatSessionProvider(widget.characterId).notifier)
          .refreshRemoteSession(),
    );
  }

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  PluginSandboxController _controllerFor(String sourceId) {
    return _sandboxControllers.putIfAbsent(
      sourceId,
      () => PluginSandboxController(),
    );
  }

  void _disposeControllers() {
    for (final c in _sandboxControllers.values) {
      c.dispose();
    }
    _sandboxControllers.clear();
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant RightDockStatusPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.characterId != widget.characterId) {
      // 切换角色会话时重置保活池，防止旧角色的状态栏沙盒状态串台
      _mountedSourceIds.clear();
      _reloadNonceBySource.clear();
      _disposeControllers();
      _overlayMode = _DockOverlayMode.none;
    }
  }

  void _markMounted(String sourceId) {
    if (_mountedSourceIds.contains(sourceId)) return;
    if (_mountedSourceIds.length >= 5) {
      final evicted = _mountedSourceIds.removeAt(0);
      _sandboxControllers.remove(evicted)?.dispose();
    }
    _mountedSourceIds.add(sourceId);
  }

  String _resolvePluginDockedUrl(TavernPluginModel plugin, bool isDark) {
    final raw = plugin.sandboxUrl.trim();
    if (raw.isEmpty) return '';
    final base = raw.startsWith('http://') || raw.startsWith('https://')
        ? raw
        : '${TavernApiClient.instance.baseUrl}$raw';
    final sep = base.contains('?') ? '&' : '?';
    final charPart = widget.characterId.trim().isNotEmpty
        ? '&characterId=${Uri.encodeQueryComponent(widget.characterId.trim())}'
        : '';
    final nonce = _reloadNonceBySource['plugin:${plugin.id}'] ?? 0;
    return '$base${sep}theme=${isDark ? "dark" : "light"}&floating=1&docked=1$charPart&_r=$nonce';
  }

  String _resolveCardSandboxUrl(
    RightDockStatusSource source,
    bool isDark,
  ) {
    final bundle = widget.cardStatusBundle;
    final base = (bundle?.sandboxBaseUrl ?? '').trim();
    if (base.isEmpty) return '';
    final full = base.startsWith('http://') || base.startsWith('https://')
        ? base
        : '${TavernApiClient.instance.baseUrl}$base';
    final sep = full.contains('?') ? '&' : '?';
    final mode = source.kind == RightDockStatusSourceKind.cardScript
        ? 'script'
        : 'widget';
    final nonce = _reloadNonceBySource[source.id] ?? 0;
    final params = <String>[
      'mode=$mode',
      'theme=${isDark ? "dark" : "light"}',
      'docked=1',
      if (source.scriptId.isNotEmpty)
        'scriptId=${Uri.encodeQueryComponent(source.scriptId)}',
      if (source.defaultButtonName.isNotEmpty)
        'button=${Uri.encodeQueryComponent(source.defaultButtonName)}',
      '_r=$nonce',
    ].join('&');
    return '$full$sep$params';
  }

  void _refreshActiveSource(RightDockStatusSource active) {
    setState(() {
      _reloadNonceBySource[active.id] =
          (_reloadNonceBySource[active.id] ?? 0) + 1;
    });
    if (active.kind != RightDockStatusSourceKind.pluginSandbox) {
      widget.onRefreshCardStatus?.call();
    } else {
      unawaited(ref.read(pluginCenterProvider.notifier).syncFromServer());
    }
  }

  RightDockStatusSource? _findPreferredStatusSandboxSource() {
    final sandboxSources = widget.sources
        .where((s) => s.kind == RightDockStatusSourceKind.pluginSandbox)
        .toList();
    if (sandboxSources.isEmpty) return null;
    final selectedId = ref.read(rightDockSelectedSourceProvider);
    final selectedMatch = sandboxSources
        .where((s) => s.id == selectedId)
        .cast<RightDockStatusSource?>()
        .firstOrNull;
    if (selectedMatch != null &&
        selectedMatch.plugin != null &&
        _looksLikeStatusPlugin(selectedMatch.plugin!)) {
      return selectedMatch;
    }
    for (final s in sandboxSources) {
      if (s.plugin != null && _looksLikeStatusPlugin(s.plugin!)) {
        return s;
      }
    }
    return selectedMatch ?? sandboxSources.first;
  }

  void _applyTaskHallItemToStatus(TaskHallItem item) {
    final target = _findPreferredStatusSandboxSource();
    if (target == null) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                '已复制《${item.title}》，请粘贴到状态栏任务补充要求',
                style: const TextStyle(fontSize: 12.5),
              ),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
      return;
    }
    ref.read(rightDockSelectedSourceProvider.notifier).state = target.id;
    setState(() {
      _overlayMode = _DockOverlayMode.none;
      _markMounted(target.id);
    });
    final ctrl = _controllerFor(target.id);
    final payload = <String, dynamic>{
      'type': 'task_hall_apply',
      'title': item.title,
      'category': item.category,
      'kind': item.kind,
      'content': item.content,
    };
    // 通过三端沙盒就绪队列精确下发一次（若首次挂载未就绪会自动暂存并在 ready 后 flush，绝不重复拼接）
    ctrl.postMessage(payload);
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '已将《${item.title}》发送至「${target.title}」（同时已复制到剪贴板）',
              style: const TextStyle(fontSize: 12.2),
            ),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ),
        );
    }
  }

  void _openExpandedModal(RightDockStatusSource active) {
    if (_showArcadia) {
      unawaited(() async {
        await showArcadiaTerminalDialog(
          context,
          characterId: widget.characterId,
          accentColor: widget.accentColor,
          onStateChanged: () {
            if (mounted) {
              setState(() => _arcadiaRefreshNonce += 1);
            }
            unawaited(
              ref
                  .read(chatSessionProvider(widget.characterId).notifier)
                  .refreshRemoteSession(),
            );
          },
        );
        if (mounted) {
          setState(() => _arcadiaRefreshNonce += 1);
        }
      }());
      return;
    }
    if (_showTaskHall) {
      unawaited(
        showTaskHallDialog(
          context,
          characterId: widget.characterId,
          accentColor: widget.accentColor,
          hasTargetStatusSandbox: _findPreferredStatusSandboxSource() != null,
          onApplyToStatusSandbox: _applyTaskHallItemToStatus,
          onWorldbookImported: () =>
              unawaited(ref.read(chatSessionProvider(widget.characterId).notifier).refreshRemoteSession()),
          onAcceptedToArcadia: _onTaskAcceptedToArcadia,
        ),
      );
      return;
    }
    if (active.kind == RightDockStatusSourceKind.pluginSandbox &&
        active.plugin != null) {
      unawaited(
        showPluginDetailDialog(
          context,
          plugin: active.plugin!,
          activeCharacterId: widget.characterId,
        ),
      );
      return;
    }
    widget.onOpenFullCardStatus?.call();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final sources = widget.sources;
    if (sources.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            '当前未启用带状态栏的插件或角色卡面板',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: tokens.secondaryText),
          ),
        ),
      );
    }

    final validIds = sources.map((s) => s.id).toSet();
    final staleIds =
        _mountedSourceIds.where((id) => !validIds.contains(id)).toList();
    for (final stale in staleIds) {
      _mountedSourceIds.remove(stale);
      _sandboxControllers.remove(stale)?.dispose();
    }

    final selectedId = ref.watch(rightDockSelectedSourceProvider);
    final activeSource = sources.firstWhere(
      (s) => s.id == selectedId,
      orElse: () => sources.first,
    );

    if (widget.isPanelVisible) {
      _markMounted(activeSource.id);
    }

    final session = ref.watch(chatSessionProvider(widget.characterId));
    final chatCtrl = ref.read(chatSessionProvider(widget.characterId).notifier);
    final activeMountedIdx = _mountedSourceIds.indexOf(activeSource.id);

    return Column(
      key: const Key('right_dock_status_panel'),
      children: [
        // 顶部紧凑源切换栏 + 原生阿卡狄亚/任务大厅 + 宽屏速切 / 刷新 / 弹出大窗按钮（280px~1080px 全宽度自适应零溢出）
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 8, 6),
          child: LayoutBuilder(
            builder: (context, barBox) {
              final showQuickLabels = barBox.maxWidth >= 340;
              return Row(
                children: [
                  Expanded(
                    child: sources.length == 1
                        ? Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: widget.accentColor.withOpacityCompat(0.18),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  activeSource.badge,
                                  style: TextStyle(
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w700,
                                    color: widget.accentColor,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  activeSource.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.2,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                            ],
                          )
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: sources.map((src) {
                                final isSelected =
                                    _overlayMode == _DockOverlayMode.none &&
                                        src.id == activeSource.id;
                                return Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      key: Key('right_dock_source_${src.id}'),
                                      borderRadius: BorderRadius.circular(999),
                                      onTap: () {
                                        if (_overlayMode !=
                                            _DockOverlayMode.none) {
                                          setState(() => _overlayMode =
                                              _DockOverlayMode.none);
                                        }
                                        ref
                                            .read(
                                              rightDockSelectedSourceProvider
                                                  .notifier,
                                            )
                                            .state = src.id;
                                        if (src.kind ==
                                                RightDockStatusSourceKind
                                                    .pluginSandbox &&
                                            src.plugin != null) {
                                          final fl =
                                              ref.read(floatingPluginProvider);
                                          if (fl.expanded &&
                                              fl.activePluginId ==
                                                  src.plugin!.id) {
                                            ref
                                                .read(
                                                  floatingPluginProvider
                                                      .notifier,
                                                )
                                                .minimize();
                                          }
                                        }
                                      },
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 160),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 4.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isSelected
                                              ? widget.accentColor
                                                  .withOpacityCompat(
                                                  tokens.isDark ? 0.25 : 0.16,
                                                )
                                              : tokens.primaryText
                                                  .withOpacityCompat(0.06),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color: isSelected
                                                ? widget.accentColor
                                                    .withOpacityCompat(0.55)
                                                : tokens.glassBorder
                                                    .withOpacityCompat(0.65),
                                          ),
                                        ),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 136,
                                          ),
                                          child: Text(
                                            src.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.4,
                                              fontWeight: isSelected
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: isSelected
                                                  ? tokens.primaryText
                                                  : tokens.secondaryText,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                  ),
                  const SizedBox(width: 4),
                  // 原生阿卡狄亚终端快捷切换按钮
                  Tooltip(
                    message: '阿卡狄亚终端（人物/物品/万界频道/工坊）',
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: const Key('right_dock_arcadia_btn'),
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => setState(() {
                          _overlayMode = _showArcadia
                              ? _DockOverlayMode.none
                              : _DockOverlayMode.arcadia;
                        }),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: EdgeInsets.symmetric(
                            horizontal: showQuickLabels ? 7 : 6,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: _showArcadia
                                ? const Color(0xFFF472B6).withOpacityCompat(
                                    tokens.isDark ? 0.28 : 0.18,
                                  )
                                : tokens.primaryText.withOpacityCompat(0.06),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: _showArcadia
                                  ? const Color(0xFFF472B6)
                                      .withOpacityCompat(0.6)
                                  : tokens.glassBorder.withOpacityCompat(0.65),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.explore_outlined,
                                size: 13.5,
                                color: _showArcadia
                                    ? const Color(0xFFF472B6)
                                    : tokens.secondaryText,
                              ),
                              if (showQuickLabels) ...[
                                const SizedBox(width: 3),
                                Text(
                                  '阿卡狄亚',
                                  style: TextStyle(
                                    fontSize: 10.6,
                                    fontWeight: _showArcadia
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    color: _showArcadia
                                        ? tokens.primaryText
                                        : tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  // 任务大厅快捷切换按钮（原生整合 https://renwu.momoaisite.com/）
                  Tooltip(
                    message: '状态栏任务大厅',
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: const Key('right_dock_task_hall_btn'),
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => setState(() {
                          _overlayMode = _showTaskHall
                              ? _DockOverlayMode.none
                              : _DockOverlayMode.taskHall;
                        }),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: EdgeInsets.symmetric(
                            horizontal: showQuickLabels ? 7 : 6,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: _showTaskHall
                                ? widget.accentColor.withOpacityCompat(
                                    tokens.isDark ? 0.28 : 0.18,
                                  )
                                : tokens.primaryText.withOpacityCompat(0.06),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: _showTaskHall
                                  ? widget.accentColor.withOpacityCompat(0.6)
                                  : tokens.glassBorder.withOpacityCompat(0.65),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.assignment_outlined,
                                size: 13.5,
                                color: _showTaskHall
                                    ? widget.accentColor
                                    : tokens.secondaryText,
                              ),
                              if (showQuickLabels) ...[
                                const SizedBox(width: 3),
                                Text(
                                  '任务',
                                  style: TextStyle(
                                    fontSize: 10.6,
                                    fontWeight: _showTaskHall
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    color: _showTaskHall
                                        ? tokens.primaryText
                                        : tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (widget.onCycleWidthPreset != null)
                    IconButton(
                      key: const Key('right_dock_width_preset_btn'),
                      tooltip: '切换侧栏宽度（也可拖动左边缘自由拉伸）',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 26,
                        height: 26,
                      ),
                      icon: Icon(
                        Icons.swap_horiz_rounded,
                        size: 16,
                        color: tokens.secondaryText,
                      ),
                      onPressed: widget.onCycleWidthPreset,
                    ),
                  if (_overlayMode == _DockOverlayMode.none)
                    IconButton(
                      key: const Key('right_dock_status_refresh_btn'),
                      tooltip: '刷新状态栏',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 26,
                        height: 26,
                      ),
                      icon: Icon(
                        Icons.refresh_rounded,
                        size: 15.5,
                        color: tokens.secondaryText,
                      ),
                      onPressed: () => _refreshActiveSource(activeSource),
                    ),
                  if (_overlayMode != _DockOverlayMode.none ||
                      activeSource.kind ==
                          RightDockStatusSourceKind.pluginSandbox ||
                      widget.onOpenFullCardStatus != null)
                    IconButton(
                      key: const Key('right_dock_status_expand_btn'),
                      tooltip: _showArcadia
                          ? '全屏三栏打开阿卡狄亚终端'
                          : (_showTaskHall ? '大窗打开任务大厅' : '放大弹窗查看'),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 26,
                        height: 26,
                      ),
                      icon: Icon(
                        Icons.open_in_full_rounded,
                        size: 14.5,
                        color: tokens.secondaryText,
                      ),
                      onPressed: () => _openExpandedModal(activeSource),
                    ),
                ],
              );
            },
          ),
        ),

        // 状态栏内容主体（保活 IndexedStack，切源/切阿卡狄亚/切任务大厅/切回工具箱绝不重载）
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.isDark
                      ? const Color(0xFF12151F)
                      : const Color(0xFFF6F7FB),
                  border: Border.all(
                    color: tokens.glassBorder.withOpacityCompat(0.75),
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Offstage(
                      offstage: _overlayMode != _DockOverlayMode.none,
                      child: _mountedSourceIds.isEmpty || activeMountedIdx < 0
                          ? const SizedBox.shrink()
                          : IndexedStack(
                              index: activeMountedIdx,
                              children: _mountedSourceIds.map((srcId) {
                                final src =
                                    sources.firstWhere((s) => s.id == srcId);
                                final isCurrent =
                                    _overlayMode == _DockOverlayMode.none &&
                                        src.id == activeSource.id;
                                return _buildSourceBody(
                                  context: context,
                                  source: src,
                                  isCurrentVisible:
                                      widget.isPanelVisible && isCurrent,
                                  chatRevision: session.completedAssistantNonce,
                                  activePresetId: session.presetId,
                                  onChatMutated: () {
                                    unawaited(chatCtrl.refreshRemoteSession());
                                    widget.onRefreshCardStatus?.call();
                                  },
                                );
                              }).toList(),
                            ),
                    ),
                    if (_showTaskHall)
                      TaskHallPanel(
                        characterId: widget.characterId,
                        accentColor: widget.accentColor,
                        compact: true,
                        hasTargetStatusSandbox:
                            _findPreferredStatusSandboxSource() != null,
                        onApplyToStatusSandbox: _applyTaskHallItemToStatus,
                        onWorldbookImported: () =>
                            unawaited(chatCtrl.refreshRemoteSession()),
                        onAcceptedToArcadia: _onTaskAcceptedToArcadia,
                      ),
                    if (_showArcadia)
                      ArcadiaTerminalView(
                        characterId: widget.characterId,
                        accentColor: widget.accentColor,
                        compact: true,
                        refreshNonce: _arcadiaRefreshNonce,
                        initialTab: _arcadiaPreferredTab,
                        onStateChanged: () =>
                            unawaited(chatCtrl.refreshRemoteSession()),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceBody({
    required BuildContext context,
    required RightDockStatusSource source,
    required bool isCurrentVisible,
    required int chatRevision,
    required String activePresetId,
    required VoidCallback onChatMutated,
  }) {
    final tokens = context.tavernTokens;

    if (source.kind == RightDockStatusSourceKind.cardMvu) {
      return _CompactCardMvuView(
        bundle: widget.cardStatusBundle!,
        accentColor: widget.accentColor,
        onOpenFull: widget.onOpenFullCardStatus,
      );
    }

    final url = source.kind == RightDockStatusSourceKind.pluginSandbox
        ? _resolvePluginDockedUrl(source.plugin!, tokens.isDark)
        : _resolveCardSandboxUrl(source, tokens.isDark);

    if (url.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            '状态栏地址暂未就绪，请点击右上角刷新重试',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: tokens.secondaryText),
          ),
        ),
      );
    }

    if (_isWidgetTest) {
      return Container(
        key: Key('right_dock_sandbox_preview_${source.id}'),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.dashboard_customize_rounded,
              size: 28,
              color: widget.accentColor,
            ),
            const SizedBox(height: 8),
            Text(
              source.title,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${source.badge} · 已停靠至右侧栏',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: tokens.secondaryText),
            ),
          ],
        ),
      );
    }

    return PluginSandboxView(
      key: ValueKey('right_dock_sandbox_${source.id}_${widget.characterId}'),
      sandboxUrl: url,
      isVisible: isCurrentVisible,
      chatRevision: chatRevision,
      activePresetId: activePresetId,
      controller: _controllerFor(source.id),
      onStateSynced: () =>
          unawaited(ref.read(pluginCenterProvider.notifier).syncFromServer()),
      onSlashCommand: widget.onSlashCommand,
      onChatMutated: onChatMutated,
      onPresetChanged: () {
        unawaited(ref.read(presetLibraryProvider.notifier).refresh());
        onChatMutated();
      },
    );
  }
}

/// 角色卡 MVU 结构化变量在右侧停靠栏中的紧凑原生呈现
class _CompactCardMvuView extends StatelessWidget {
  const _CompactCardMvuView({
    required this.bundle,
    required this.accentColor,
    this.onOpenFull,
  });

  final CardStatusBundle bundle;
  final Color accentColor;
  final VoidCallback? onOpenFull;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final entries = bundle.statData.entries.toList();

    return ListView(
      key: const Key('right_dock_mvu_list'),
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
      children: [
        if (bundle.lastDiff.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(9),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: accentColor.withOpacityCompat(tokens.isDark ? 0.14 : 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: accentColor.withOpacityCompat(0.28)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本轮数值变动',
                  style: TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w700,
                    color: accentColor,
                  ),
                ),
                const SizedBox(height: 5),
                ...bundle.lastDiff.take(5).map(
                      (d) => Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          '• ${d.label}：${d.summary.isNotEmpty ? d.summary : '${d.after ?? ''}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.4,
                            color: tokens.primaryText,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ],
        ...entries.map((entry) {
          final val = entry.value;
          if (val is Map) {
            final mapVal = Map<String, dynamic>.from(val);
            return _MvuGroupCard(
              title: entry.key,
              data: mapVal,
              accentColor: accentColor,
            );
          }
          return _MvuFlatRowCard(
            label: entry.key,
            value: _formatMvuValue(val),
            accentColor: accentColor,
          );
        }),
        if (onOpenFull != null) ...[
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor:
                    readableRightDockAccent(accentColor, tokens.isDark),
                side: BorderSide(
                  color: readableRightDockAccent(accentColor, tokens.isDark)
                      .withOpacityCompat(0.45),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: onOpenFull,
              icon: const Icon(Icons.tune_rounded, size: 14),
              label: const Text(
                '编辑变量 / 完整状态面板',
                style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ],
    );
  }

  static String _formatMvuValue(dynamic value) {
    if (value == null) return '—';
    if (value is List) {
      if (value.isEmpty) return '无';
      return value.map((e) => e.toString()).join('、');
    }
    if (value is Map) {
      if (value.isEmpty) return '—';
      return value.entries.map((e) => '${e.key}:${e.value}').join(' | ');
    }
    return value.toString();
  }
}

class _MvuGroupCard extends StatelessWidget {
  const _MvuGroupCard({
    required this.title,
    required this.data,
    required this.accentColor,
  });

  final String title;
  final Map<String, dynamic> data;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: tokens.isDark
            ? Colors.white.withOpacityCompat(0.04)
            : Colors.black.withOpacityCompat(0.03),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: tokens.glassBorder.withOpacityCompat(0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 3,
                height: 12,
                decoration: BoxDecoration(
                  color: accentColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...data.entries.map((kv) {
            final vText = _CompactCardMvuView._formatMvuValue(kv.value);
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 88,
                    child: Text(
                      kv.key,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.4,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      vText,
                      style: TextStyle(
                        fontSize: 11.6,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _MvuFlatRowCard extends StatelessWidget {
  const _MvuFlatRowCard({
    required this.label,
    required this.value,
    required this.accentColor,
  });

  final String label;
  final String value;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: tokens.isDark
            ? Colors.white.withOpacityCompat(0.04)
            : Colors.black.withOpacityCompat(0.03),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.glassBorder.withOpacityCompat(0.55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            flex: 4,
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.6,
                color: tokens.secondaryText,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 11.8,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
