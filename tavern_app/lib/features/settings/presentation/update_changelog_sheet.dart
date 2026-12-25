import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/android_update.dart'
    show ApkReleaseNotes, ReleaseNotesCard, formatApkSizeMb;
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../core/windows_update.dart' show kWindowsBuildNumber;

@immutable
class ReleaseChangelogEntry {
  const ReleaseChangelogEntry({
    required this.build,
    required this.size,
    this.sha256 = '',
    this.isLatest = false,
    this.notes,
  });

  final int build;
  final int size;
  final String sha256;
  final bool isLatest;
  final ApkReleaseNotes? notes;

  static ReleaseChangelogEntry? tryParse(Map<String, dynamic> raw) {
    final build = raw['build'];
    if (build is! int || build <= 0) return null;
    final size = (raw['size'] ?? raw['installerSize'] ?? 0);
    return ReleaseChangelogEntry(
      build: build,
      size: size is num ? size.toInt() : 0,
      sha256: (raw['sha256'] ?? raw['installerSha256'] ?? '').toString().trim(),
      isLatest: raw['isLatest'] == true,
      notes: ApkReleaseNotes.tryParse(raw['notes']),
    );
  }
}

/// 墨屿酒馆 · 双端版本更新日志中心（支持 Android / Windows 切换、校验码复制与当前版本高亮）
Future<void> showAppChangelogSheet(
  BuildContext context, {
  String? preferredPlatform,
  List<ReleaseChangelogEntry>? initialWindowsEntries,
  List<ReleaseChangelogEntry>? initialAndroidEntries,
}) async {
  final defaultPlatform = preferredPlatform ??
      ((!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
          ? 'windows'
          : 'android');
  final isWide = isTabletOrDesktopLayout(context);
  if (isWide) {
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: _AppChangelogPanel(
          asDialog: true,
          initialPlatform: defaultPlatform,
          initialWindowsEntries: initialWindowsEntries,
          initialAndroidEntries: initialAndroidEntries,
        ),
      ),
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AppChangelogPanel(
      asDialog: false,
      initialPlatform: defaultPlatform,
      initialWindowsEntries: initialWindowsEntries,
      initialAndroidEntries: initialAndroidEntries,
    ),
  );
}

class _AppChangelogPanel extends StatefulWidget {
  const _AppChangelogPanel({
    required this.asDialog,
    required this.initialPlatform,
    this.initialWindowsEntries,
    this.initialAndroidEntries,
  });

  final bool asDialog;
  final String initialPlatform;
  final List<ReleaseChangelogEntry>? initialWindowsEntries;
  final List<ReleaseChangelogEntry>? initialAndroidEntries;

  @override
  State<_AppChangelogPanel> createState() => _AppChangelogPanelState();
}

class _AppChangelogPanelState extends State<_AppChangelogPanel> {
  late String _platform = widget.initialPlatform;
  final Map<String, List<ReleaseChangelogEntry>> _cache = {};
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialWindowsEntries != null) {
      _cache['windows'] = widget.initialWindowsEntries!;
    }
    if (widget.initialAndroidEntries != null) {
      _cache['android'] = widget.initialAndroidEntries!;
    }
    if (!_cache.containsKey(_platform)) {
      unawaited(_fetchPlatform(_platform));
    }
  }

  Future<void> _fetchPlatform(String platform) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await TavernApiClient.instance
          .getJson('/api/app/changelog?platform=$platform&limit=10');
      final rawItems = res['items'];
      final parsed = <ReleaseChangelogEntry>[];
      if (rawItems is List) {
        for (final item in rawItems.whereType<Map>()) {
          final entry =
              ReleaseChangelogEntry.tryParse(Map<String, dynamic>.from(item));
          if (entry != null) parsed.add(entry);
        }
      }
      if (!mounted) return;
      setState(() {
        _cache[platform] = parsed;
        _loading = false;
      });
    } catch (_) {
      // 兼容尚未升级 changelog 接口的旧后端：平滑降级拉取 /latest
      try {
        final latestRaw = await TavernApiClient.instance
            .getJson('/api/app/$platform/latest');
        final fallback = ReleaseChangelogEntry.tryParse({
          ...latestRaw,
          'isLatest': true,
        });
        if (!mounted) return;
        setState(() {
          _cache[platform] = fallback != null ? [fallback] : const [];
          _loading = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = '暂时无法获取云端更新日志，请检查网络连接后重试';
        });
      }
    }
  }

  void _selectPlatform(String next) {
    if (_platform == next) return;
    setState(() {
      _platform = next;
      _error = null;
    });
    if (!_cache.containsKey(next)) {
      unawaited(_fetchPlatform(next));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final items = _cache[_platform] ?? const <ReleaseChangelogEntry>[];

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: widget.asDialog ? 580 : double.infinity,
        maxHeight: MediaQuery.sizeOf(context).height * 0.84,
      ),
      child: Material(
        key: const Key('app_changelog_sheet_panel'),
        color: tokens.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: widget.asDialog
              ? BorderRadius.circular(24)
              : const BorderRadius.vertical(top: Radius.circular(24)),
          side: BorderSide(color: tokens.glassBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.16),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.new_releases_rounded,
                        size: 19,
                        color: tokens.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '版本更新日志与公告',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          Text(
                            kWindowsBuildNumber > 0
                                ? '当前运行桌面版 Build #$kWindowsBuildNumber'
                                : '查看最新正式版新增特性与优化记录',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.8,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '刷新更新日志',
                      onPressed:
                          _loading ? null : () => _fetchPlatform(_platform),
                      icon: Icon(
                        Icons.refresh_rounded,
                        size: 19,
                        color: tokens.secondaryText,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      key: const Key('changelog_tab_windows'),
                      selected: _platform == 'windows',
                      selectedColor: tokens.accent.withOpacityCompat(0.20),
                      label: const Text('Windows 桌面端'),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _selectPlatform('windows'),
                    ),
                    ChoiceChip(
                      key: const Key('changelog_tab_android'),
                      selected: _platform == 'android',
                      selectedColor: tokens.accent.withOpacityCompat(0.20),
                      label: const Text('Android 安卓端'),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _selectPlatform('android'),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),
              Flexible(
                child: _loading && items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: Center(
                          child: CircularProgressIndicator(
                            color: tokens.accent,
                          ),
                        ),
                      )
                    : (_error != null && items.isEmpty)
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton(
                                  onPressed: () => _fetchPlatform(_platform),
                                  child: const Text('重试加载'),
                                ),
                              ],
                            ),
                          )
                        : items.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.all(28),
                                child: Text(
                                  '暂未查询到该平台的正式版更新公告',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                shrinkWrap: true,
                                padding:
                                    const EdgeInsets.fromLTRB(18, 14, 18, 18),
                                itemCount: items.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 12),
                                itemBuilder: (ctx, idx) {
                                  final item = items[idx];
                                  final isCurrentWin =
                                      _platform == 'windows' &&
                                          kWindowsBuildNumber > 0 &&
                                          item.build == kWindowsBuildNumber;
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 4,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            'Build #${item.build}',
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w800,
                                              color: tokens.primaryText,
                                            ),
                                          ),
                                          if (item.isLatest)
                                            _TagBadge(
                                              label: '最新正式版',
                                              color: tokens.accent,
                                            ),
                                          if (isCurrentWin)
                                            const _TagBadge(
                                              label: '当前版本',
                                              color: Color(0xFF10B981),
                                            ),
                                          if (item.size > 0)
                                            Text(
                                              formatApkSizeMb(item.size),
                                              style: TextStyle(
                                                fontSize: 11.8,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          if (item.sha256.length >= 12)
                                            InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              onTap: () async {
                                                await Clipboard.setData(
                                                  ClipboardData(
                                                    text: item.sha256,
                                                  ),
                                                );
                                                if (ctx.mounted) {
                                                  ScaffoldMessenger.of(ctx)
                                                      .showSnackBar(
                                                    SnackBar(
                                                      content: Text(
                                                        '已复制 Build #${item.build} SHA-256 校验码',
                                                      ),
                                                      duration: const Duration(
                                                        seconds: 2,
                                                      ),
                                                    ),
                                                  );
                                                }
                                              },
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 4,
                                                  vertical: 2,
                                                ),
                                                child: Text(
                                                  'SHA256: ${item.sha256.substring(0, 10)}…',
                                                  style: TextStyle(
                                                    fontSize: 11.2,
                                                    color: tokens.secondaryText,
                                                    decoration: TextDecoration
                                                        .underline,
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      ReleaseNotesCard(notes: item.notes),
                                    ],
                                  );
                                },
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TagBadge extends StatelessWidget {
  const _TagBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.42), width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
