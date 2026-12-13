import 'dart:math' as math;
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 最近使用命令历史存储（空搜索时优先展示常用指令）
class DesktopCommandPaletteRecents {
  DesktopCommandPaletteRecents._();

  static final DesktopCommandPaletteRecents instance =
      DesktopCommandPaletteRecents._();
  static const int _maxRecentIds = 8;

  final List<String> _recentIds = <String>[];

  List<String> get recentIds => List<String>.unmodifiable(_recentIds);

  void record(String id) {
    final clean = id.trim();
    if (clean.isEmpty) return;
    _recentIds.remove(clean);
    _recentIds.insert(0, clean);
    if (_recentIds.length > _maxRecentIds) {
      _recentIds.removeRange(_maxRecentIds, _recentIds.length);
    }
  }

  /// 返回最近使用加分（最新使用返回最高分，未命中返回 0）
  int recentBoost(String id) {
    final idx = _recentIds.indexOf(id);
    if (idx < 0) return 0;
    return 500 - idx * 40;
  }

  bool contains(String id) => _recentIds.contains(id);

  @visibleForTesting
  void resetForTest() {
    _recentIds.clear();
  }
}

/// 桌面端星穹命令面板条目分类枚举
enum DesktopPaletteEntryKind {
  /// 角色预设与卡面
  character,

  /// 世界书与设定集
  worldbook,

  /// 页面与视图导航
  navigation,

  /// 快捷桌面指令
  action,
}

/// 桌面端星穹命令面板单条指令数据模型
class DesktopPaletteEntry {
  const DesktopPaletteEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    this.badge,
    this.shortcut,
    required this.icon,
    required this.kind,
    this.keywords = const <String>[],
    required this.onSelected,
    this.pinned = false,
    this.requiresConfirmation = false,
    this.confirmationMessage,
  });

  /// 唯一标识符
  final String id;

  /// 主标题
  final String title;

  /// 副标题描述
  final String subtitle;

  /// 可选右上角或尾部的状态/分类徽章文本
  final String? badge;

  /// 可选快捷键展示文本（如 `Ctrl+N`）
  final String? shortcut;

  /// 条目图标
  final IconData icon;

  /// 条目所属分类
  final DesktopPaletteEntryKind kind;

  /// 用于模糊检索的额外同义词/拼音/标签列表
  final List<String> keywords;

  /// 选中并确认执行时的回调
  final VoidCallback onSelected;

  /// 是否置顶优先排序
  final bool pinned;

  /// 执行前是否弹出二次确认（保护删除、付费切换等高影响指令）
  final bool requiresConfirmation;

  /// 二次确认弹窗提示文案
  final String? confirmationMessage;
}

/// 弹出 `Ctrl+K` 全局星穹命令面板（模态居中琉璃对话框）
Future<void> showDesktopCommandPalette({
  required BuildContext context,
  required List<DesktopPaletteEntry> entries,
  required Color accentColor,
  required Color secondaryColor,
  required Color surfaceColor,
  required Color primaryTextColor,
  required Color secondaryTextColor,
  required Color borderColor,
  required bool isDark,
  String hintText = '搜索角色、世界书或执行桌面指令…',
}) async {
  // 打开前记录原焦点，关闭后自动归还（避免键盘焦点丢失）
  final FocusNode? previousFocus = FocusManager.instance.primaryFocus;
  try {
    await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭星穹命令面板',
    barrierColor: Colors.black.withValues(alpha: isDark ? 0.56 : 0.34),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (
      BuildContext dialogContext,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
    ) {
      return SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            child: _DesktopCommandPaletteDialog(
              entries: entries,
              accentColor: accentColor,
              secondaryColor: secondaryColor,
              surfaceColor: surfaceColor,
              primaryTextColor: primaryTextColor,
              secondaryTextColor: secondaryTextColor,
              borderColor: borderColor,
              isDark: isDark,
              hintText: hintText,
            ),
          ),
        ),
      );
    },
    transitionBuilder: (
      BuildContext context,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child,
    ) {
      final Animation<double> curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
  } finally {
    if (previousFocus != null && previousFocus.canRequestFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (previousFocus.canRequestFocus) {
          previousFocus.requestFocus();
        }
      });
    }
  }
}

/// 内部星穹命令面板主体对话框组件
class _DesktopCommandPaletteDialog extends StatefulWidget {
  const _DesktopCommandPaletteDialog({
    required this.entries,
    required this.accentColor,
    required this.secondaryColor,
    required this.surfaceColor,
    required this.primaryTextColor,
    required this.secondaryTextColor,
    required this.borderColor,
    required this.isDark,
    required this.hintText,
  });

  final List<DesktopPaletteEntry> entries;
  final Color accentColor;
  final Color secondaryColor;
  final Color surfaceColor;
  final Color primaryTextColor;
  final Color secondaryTextColor;
  final Color borderColor;
  final bool isDark;
  final String hintText;

  @override
  State<_DesktopCommandPaletteDialog> createState() =>
      _DesktopCommandPaletteDialogState();
}

class _DesktopCommandPaletteDialogState
    extends State<_DesktopCommandPaletteDialog> {
  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;
  late final ScrollController _listScrollController;

  /// 当前激活的分类筛选（null 表示“全部”）
  DesktopPaletteEntryKind? _selectedKind;

  /// 当前高亮选中的列表索引
  int _selectedIndex = 0;

  /// 预计算小写检索索引，避免每次按键对全量条目重复做 `.toLowerCase()`
  late List<_IndexedEntry> _indexedEntries;

  /// 缓存的过滤后结果列表
  late List<DesktopPaletteEntry> _filteredEntries;

  /// 统一固定单行高度（64px），保证键盘上下移动滚动零错位
  static const double _itemExtent = 64.0;

  static const List<DesktopPaletteEntryKind?> _categories =
      <DesktopPaletteEntryKind?>[
    null,
    DesktopPaletteEntryKind.character,
    DesktopPaletteEntryKind.worldbook,
    DesktopPaletteEntryKind.navigation,
    DesktopPaletteEntryKind.action,
  ];

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
    _listScrollController = ScrollController();
    _indexedEntries = _buildIndex(widget.entries);
    _filteredEntries = _computeFilteredEntries();

    // 在首帧构建后自动聚焦搜索框
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(covariant _DesktopCommandPaletteDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entries != widget.entries) {
      _indexedEntries = _buildIndex(widget.entries);
      _recomputeFilter(resetSelection: false);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  List<_IndexedEntry> _buildIndex(List<DesktopPaletteEntry> entries) {
    return <_IndexedEntry>[
      for (int i = 0; i < entries.length; i++)
        _IndexedEntry(
          entry: entries[i],
          originalIndex: i,
          titleLower: entries[i].title.toLowerCase(),
          subtitleLower: entries[i].subtitle.toLowerCase(),
          badgeLower: (entries[i].badge ?? '').toLowerCase(),
          keywordsLower: entries[i]
              .keywords
              .map((String k) => k.toLowerCase())
              .toList(growable: false),
        ),
    ];
  }

  /// 执行实时多维度模糊过滤与置顶/最近使用/相关度排序
  List<DesktopPaletteEntry> _computeFilteredEntries() {
    final String rawQuery = _searchController.text.trim().toLowerCase();
    final List<String> tokens = rawQuery.isEmpty
        ? const <String>[]
        : rawQuery
            .split(RegExp(r'\s+'))
            .where((String t) => t.isNotEmpty)
            .toList();

    final List<_ScoredEntry> scored = <_ScoredEntry>[];

    for (final _IndexedEntry item in _indexedEntries) {
      final DesktopPaletteEntry entry = item.entry;

      // 分类胶囊过滤
      if (_selectedKind != null && entry.kind != _selectedKind) {
        continue;
      }

      final int recentBoost =
          DesktopCommandPaletteRecents.instance.recentBoost(entry.id);

      if (tokens.isEmpty) {
        scored.add(
          _ScoredEntry(
            entry: entry,
            score: (entry.pinned ? 1000 : 0) + recentBoost,
            originalIndex: item.originalIndex,
          ),
        );
        continue;
      }

      final int matchScore = _scoreEntryMatch(item, tokens);
      if (matchScore > 0) {
        scored.add(
          _ScoredEntry(
            entry: entry,
            score: matchScore +
                (entry.pinned ? 200 : 0) +
                (recentBoost > 0 ? 60 : 0),
            originalIndex: item.originalIndex,
          ),
        );
      }
    }

    scored.sort((_ScoredEntry a, _ScoredEntry b) {
      final int byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.originalIndex.compareTo(b.originalIndex);
    });

    return scored.map((_ScoredEntry e) => e.entry).toList(growable: false);
  }

  /// 计算单条目对所有分词的匹配分值；任意分词未命中则返回 0
  int _scoreEntryMatch(_IndexedEntry item, List<String> tokens) {
    final String titleLower = item.titleLower;
    final String subtitleLower = item.subtitleLower;
    final String badgeLower = item.badgeLower;
    final List<String> keywordsLower = item.keywordsLower;

    int totalScore = 0;

    for (final String token in tokens) {
      int tokenScore = 0;

      if (titleLower == token) {
        tokenScore = 120;
      } else if (titleLower.startsWith(token)) {
        tokenScore = 95;
      } else if (titleLower.contains(token)) {
        tokenScore = 75;
      } else if (keywordsLower.any((String k) => k.contains(token))) {
        tokenScore = 60;
      } else if (badgeLower.contains(token)) {
        tokenScore = 50;
      } else if (subtitleLower.contains(token)) {
        tokenScore = 38;
      } else if (_isSubsequence(token, titleLower) ||
          keywordsLower.any((String k) => _isSubsequence(token, k))) {
        // 支持顺序首字母/模糊字符子序列匹配
        tokenScore = 24;
      }

      if (tokenScore == 0) {
        return 0;
      }
      totalScore += tokenScore;
    }

    return totalScore;
  }

  /// 判断 `needle` 是否为 `haystack` 的顺序字符子序列
  bool _isSubsequence(String needle, String haystack) {
    if (needle.isEmpty) return true;
    if (needle.length > haystack.length) return false;
    int nIdx = 0;
    for (int hIdx = 0; hIdx < haystack.length && nIdx < needle.length; hIdx++) {
      if (haystack.codeUnitAt(hIdx) == needle.codeUnitAt(nIdx)) {
        nIdx++;
      }
    }
    return nIdx == needle.length;
  }

  /// 刷新过滤列表并校正选中索引
  void _recomputeFilter({bool resetSelection = true}) {
    setState(() {
      _filteredEntries = _computeFilteredEntries();
      if (_filteredEntries.isEmpty) {
        _selectedIndex = 0;
      } else if (resetSelection || _selectedIndex >= _filteredEntries.length) {
        _selectedIndex = 0;
      }
    });
    if (_listScrollController.hasClients) {
      _listScrollController.jumpTo(0.0);
    }
  }

  /// 移动高亮选中索引并确保目标行滚动进可视区域
  void _moveSelection(int delta) {
    if (_filteredEntries.isEmpty) return;
    final int count = _filteredEntries.length;
    final int nextIndex = (_selectedIndex + delta) % count;
    final int resolvedIndex = nextIndex < 0 ? nextIndex + count : nextIndex;

    setState(() {
      _selectedIndex = resolvedIndex;
    });
    _ensureSelectedVisible(resolvedIndex);
  }

  /// 确保当前高亮行在滚动视口内可见
  void _ensureSelectedVisible(int index) {
    if (!_listScrollController.hasClients) return;
    final ScrollPosition position = _listScrollController.position;
    final double itemTop = index * _itemExtent;
    final double itemBottom = itemTop + _itemExtent;
    final double viewportTop = position.pixels;
    final double viewportBottom = viewportTop + position.viewportDimension;

    if (itemTop < viewportTop) {
      _listScrollController.animateTo(
        itemTop,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
      );
    } else if (itemBottom > viewportBottom) {
      _listScrollController.animateTo(
        (itemBottom - position.viewportDimension)
            .clamp(0.0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
      );
    }
  }

  /// 使用 Tab / Shift+Tab 在分类胶囊之间循环切换
  void _cycleCategory(int delta) {
    final int currentIdx = _categories.indexOf(_selectedKind);
    final int baseIdx = currentIdx < 0 ? 0 : currentIdx;
    final int nextIdx = (baseIdx + delta) % _categories.length;
    final int resolved = nextIdx < 0 ? nextIdx + _categories.length : nextIdx;
    setState(() {
      _selectedKind = _categories[resolved];
    });
    _recomputeFilter(resetSelection: true);
    _searchFocusNode.requestFocus();
  }

  /// 确认执行当前选中的条目：高影响动作弹出二次确认，确认后记录最近使用并触发回调
  Future<void> _confirmEntry(DesktopPaletteEntry entry) async {
    if (entry.requiresConfirmation) {
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: Text('确认执行「${entry.title}」'),
          content: Text(
            entry.confirmationMessage ??
                '该指令将影响当前会话或全局配置，是否确认继续？',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('确认执行'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    DesktopCommandPaletteRecents.instance.record(entry.id);
    if (!mounted) return;
    Navigator.of(context).pop();
    entry.onSelected();
  }

  /// 键盘事件拦截：支持 ↑ / ↓ / Tab / Shift+Tab / Enter / Esc（中文输入法组字期间放行）
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    final LogicalKeyboardKey key = event.logicalKey;
    final TextRange composing = _searchController.value.composing;
    final bool isImeComposing = composing.isValid && !composing.isCollapsed;
    if (isImeComposing && key != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.tab) {
      final int delta = HardwareKeyboard.instance.isShiftPressed ? -1 : 1;
      _cycleCategory(delta);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyRepeatEvent) {
        return KeyEventResult.handled;
      }
      if (_filteredEntries.isNotEmpty &&
          _selectedIndex >= 0 &&
          _selectedIndex < _filteredEntries.length) {
        _confirmEntry(_filteredEntries[_selectedIndex]);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _kindLabel(DesktopPaletteEntryKind? kind) {
    return switch (kind) {
      null => '全部',
      DesktopPaletteEntryKind.character => '角色',
      DesktopPaletteEntryKind.worldbook => '世界书',
      DesktopPaletteEntryKind.navigation => '导航',
      DesktopPaletteEntryKind.action => '指令',
    };
  }

  Color _kindAccentColor(DesktopPaletteEntryKind kind) {
    return switch (kind) {
      DesktopPaletteEntryKind.character => widget.accentColor,
      DesktopPaletteEntryKind.worldbook => widget.secondaryColor,
      DesktopPaletteEntryKind.navigation =>
        Color.lerp(widget.accentColor, widget.secondaryColor, 0.45)!,
      DesktopPaletteEntryKind.action =>
        Color.lerp(widget.secondaryColor, widget.accentColor, 0.25)!,
    };
  }

  @override
  Widget build(BuildContext context) {
    final BorderRadius outerRadius = BorderRadius.circular(24);
    final Color glassFill = widget.surfaceColor.withValues(
      alpha: widget.isDark ? 0.84 : 0.90,
    );

    final Size viewport = MediaQuery.sizeOf(context);
    final double dialogMaxW =
        viewport.width < 1024 ? math.max(320.0, viewport.width - 32.0) : 720.0;
    final double dialogMaxH = math.min(640.0, math.max(360.0, viewport.height - 64.0));

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: dialogMaxW,
        maxHeight: dialogMaxH,
      ),
      child: Material(
        key: const Key('desktop_command_palette_dialog'),
        color: Colors.transparent,
        child: Focus(
          onKeyEvent: _handleKeyEvent,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: outerRadius,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: widget.isDark ? 0.55 : 0.16),
                  blurRadius: 42,
                  spreadRadius: 2,
                  offset: const Offset(0, 18),
                ),
                BoxShadow(
                  color: widget.accentColor.withValues(
                    alpha: widget.isDark ? 0.22 : 0.14,
                  ),
                  blurRadius: 28,
                  offset: const Offset(-6, -2),
                ),
                BoxShadow(
                  color: widget.secondaryColor.withValues(
                    alpha: widget.isDark ? 0.18 : 0.12,
                  ),
                  blurRadius: 28,
                  offset: const Offset(6, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: outerRadius,
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: CustomPaint(
                  foregroundPainter: _GlassRimBorderPainter(
                    borderRadius: 24,
                    baseBorderColor: widget.borderColor,
                    accentColor: widget.accentColor,
                    secondaryColor: widget.secondaryColor,
                    isDark: widget.isDark,
                  ),
                  child: Container(
                    decoration: BoxDecoration(
                      color: glassFill,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          widget.accentColor.withValues(
                            alpha: widget.isDark ? 0.08 : 0.05,
                          ),
                          Colors.transparent,
                          widget.secondaryColor.withValues(
                            alpha: widget.isDark ? 0.07 : 0.04,
                          ),
                        ],
                        stops: const <double>[0.0, 0.52, 1.0],
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildSearchHeader(),
                        _buildCategoryBar(),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: widget.borderColor.withValues(alpha: 0.45),
                        ),
                        Flexible(
                          child: _buildResultsList(),
                        ),
                        _buildFooterBar(),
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
  }

  /// 构建顶部星穹搜索输入栏
  Widget _buildSearchHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 10),
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  widget.accentColor.withValues(alpha: 0.24),
                  widget.secondaryColor.withValues(alpha: 0.20),
                ],
              ),
              border: Border.all(
                color: widget.accentColor.withValues(alpha: 0.38),
                width: 1,
              ),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 18,
              color: widget.accentColor,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: TextField(
              key: const Key('desktop_command_palette_input'),
              controller: _searchController,
              focusNode: _searchFocusNode,
              autofocus: true,
              style: TextStyle(
                color: widget.primaryTextColor,
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.2,
              ),
              cursorColor: widget.accentColor,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: widget.hintText,
                hintStyle: TextStyle(
                  color: widget.secondaryTextColor.withValues(alpha: 0.72),
                  fontSize: 15,
                  fontWeight: FontWeight.w400,
                ),
              ),
              onChanged: (_) => _recomputeFilter(resetSelection: true),
            ),
          ),
          if (_searchController.text.isNotEmpty)
            IconButton(
              tooltip: '清空搜索词',
              visualDensity: VisualDensity.compact,
              splashRadius: 18,
              onPressed: () {
                _searchController.clear();
                _recomputeFilter(resetSelection: true);
                _searchFocusNode.requestFocus();
              },
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: widget.secondaryTextColor,
              ),
            ),
          const SizedBox(width: 4),
          _ShortcutKeycap(
            label: 'Ctrl+K',
            accentColor: widget.accentColor,
            textColor: widget.secondaryTextColor,
            borderColor: widget.borderColor,
            isDark: widget.isDark,
          ),
        ],
      ),
    );
  }

  /// 构建顶部分类快速筛选胶囊栏（全部 / 角色 / 世界书 / 导航 / 指令）
  Widget _buildCategoryBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: _categories.map((DesktopPaletteEntryKind? kind) {
            final bool isSelected = _selectedKind == kind;
            final int count = kind == null
                ? widget.entries.length
                : widget.entries
                    .where((DesktopPaletteEntry e) => e.kind == kind)
                    .length;

            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () {
                  if (_selectedKind == kind) return;
                  setState(() {
                    _selectedKind = kind;
                  });
                  _recomputeFilter(resetSelection: true);
                  _searchFocusNode.requestFocus();
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    gradient: isSelected
                        ? LinearGradient(
                            colors: <Color>[
                              widget.accentColor.withValues(alpha: 0.26),
                              widget.secondaryColor.withValues(alpha: 0.22),
                            ],
                          )
                        : null,
                    color: isSelected
                        ? null
                        : widget.primaryTextColor.withValues(
                            alpha: widget.isDark ? 0.05 : 0.04,
                          ),
                    border: Border.all(
                      color: isSelected
                          ? widget.accentColor.withValues(alpha: 0.65)
                          : widget.borderColor.withValues(alpha: 0.45),
                      width: 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _kindLabel(kind),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.w500,
                          color: isSelected
                              ? widget.primaryTextColor
                              : widget.secondaryTextColor,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '$count',
                        style: TextStyle(
                          fontSize: 12.0,
                          fontWeight: FontWeight.w600,
                          color: isSelected
                              ? widget.accentColor
                              : widget.secondaryTextColor.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ),
    );
  }

  /// 构建可滚动的命令结果列表或空状态视图
  Widget _buildResultsList() {
    if (_filteredEntries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 46, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.search_off_rounded,
              size: 36,
              color: widget.secondaryTextColor.withValues(alpha: 0.55),
            ),
            const SizedBox(height: 10),
            Text(
              '未找到匹配的星穹指令或条目',
              style: TextStyle(
                color: widget.primaryTextColor.withValues(alpha: 0.85),
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '尝试更换关键词，或切换上方分类筛选胶囊',
              style: TextStyle(
                color: widget.secondaryTextColor.withValues(alpha: 0.72),
                fontSize: 12.5,
              ),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      controller: _listScrollController,
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      itemExtent: _itemExtent,
      itemCount: _filteredEntries.length,
      itemBuilder: (BuildContext context, int index) {
        final DesktopPaletteEntry entry = _filteredEntries[index];
        final bool isSelected = index == _selectedIndex;
        final Color itemAccent = _kindAccentColor(entry.kind);

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2.5),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) {
              if (_selectedIndex != index) {
                setState(() {
                  _selectedIndex = index;
                });
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _confirmEntry(entry),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  gradient: isSelected
                      ? LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          colors: <Color>[
                            itemAccent.withValues(
                              alpha: widget.isDark ? 0.22 : 0.14,
                            ),
                            widget.secondaryColor.withValues(
                              alpha: widget.isDark ? 0.10 : 0.06,
                            ),
                          ],
                        )
                      : null,
                  border: Border.all(
                    color: isSelected
                        ? itemAccent.withValues(alpha: 0.45)
                        : Colors.transparent,
                    width: 1,
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    // 选中项左侧发光竖条
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      width: 3.5,
                      height: isSelected ? 28 : 0,
                      margin: const EdgeInsets.only(left: 4, right: 10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(99),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            widget.accentColor,
                            widget.secondaryColor,
                          ],
                        ),
                        boxShadow: isSelected
                            ? <BoxShadow>[
                                BoxShadow(
                                  color: widget.accentColor.withValues(alpha: 0.75),
                                  blurRadius: 8,
                                  spreadRadius: 0.5,
                                ),
                              ]
                            : null,
                      ),
                    ),

                    // 条目图标容器
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: isSelected
                            ? itemAccent.withValues(alpha: 0.22)
                            : widget.primaryTextColor.withValues(
                                alpha: widget.isDark ? 0.06 : 0.05,
                              ),
                      ),
                      child: Icon(
                        entry.icon,
                        size: 18,
                        color: isSelected
                            ? itemAccent
                            : widget.secondaryTextColor,
                      ),
                    ),
                    const SizedBox(width: 12),

                    // 主副标题信息
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  entry.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: widget.primaryTextColor,
                                    fontSize: 13.5,
                                    fontWeight: isSelected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (entry.pinned) ...<Widget>[
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 12,
                                  color: widget.accentColor.withValues(alpha: 0.85),
                                ),
                              ] else if (_searchController.text.trim().isEmpty &&
                                  DesktopCommandPaletteRecents.instance
                                      .contains(entry.id)) ...<Widget>[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(5),
                                    color: widget.secondaryColor
                                        .withValues(alpha: 0.16),
                                  ),
                                  child: Text(
                                    '最近',
                                    style: TextStyle(
                                      color: widget.secondaryColor,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            entry.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: widget.secondaryTextColor
                                  .withValues(alpha: 0.82),
                              fontSize: 12.4,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // 可选分类/状态徽章
                    if (entry.badge != null &&
                        entry.badge!.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: itemAccent.withValues(alpha: 0.15),
                          border: Border.all(
                            color: itemAccent.withValues(alpha: 0.34),
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          entry.badge!,
                          style: TextStyle(
                            color: itemAccent,
                            fontSize: 11.6,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],

                    // 可选快捷键角标
                    if (entry.shortcut != null &&
                        entry.shortcut!.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(width: 8),
                      _ShortcutKeycap(
                        label: entry.shortcut!,
                        accentColor: widget.accentColor,
                        textColor: isSelected
                            ? widget.primaryTextColor
                            : widget.secondaryTextColor,
                        borderColor: widget.borderColor,
                        isDark: widget.isDark,
                        highlighted: isSelected,
                      ),
                    ],

                    const SizedBox(width: 12),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 构建底部快捷键操作提示条
  Widget _buildFooterBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        color: widget.primaryTextColor.withValues(
          alpha: widget.isDark ? 0.035 : 0.03,
        ),
        border: Border(
          top: BorderSide(
            color: widget.borderColor.withValues(alpha: 0.42),
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: <Widget>[
          Text(
            '↑↓ 选择 | Tab 切分类 | Enter 确认 | Esc 关闭',
            style: TextStyle(
              color: widget.secondaryTextColor.withValues(alpha: 0.85),
              fontSize: 12.2,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.2,
            ),
          ),
          const Spacer(),
          Text(
            '共 ${_filteredEntries.length} 项',
            style: TextStyle(
              color: widget.secondaryTextColor.withValues(alpha: 0.75),
              fontSize: 12.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// 预计算检索索引包装器
class _IndexedEntry {
  const _IndexedEntry({
    required this.entry,
    required this.originalIndex,
    required this.titleLower,
    required this.subtitleLower,
    required this.badgeLower,
    required this.keywordsLower,
  });

  final DesktopPaletteEntry entry;
  final int originalIndex;
  final String titleLower;
  final String subtitleLower;
  final String badgeLower;
  final List<String> keywordsLower;
}

/// 内部检索评分包装器
class _ScoredEntry {
  const _ScoredEntry({
    required this.entry,
    required this.score,
    required this.originalIndex,
  });

  final DesktopPaletteEntry entry;
  final int score;
  final int originalIndex;
}

/// 桌面端键盘按键胶囊角标组件
class _ShortcutKeycap extends StatelessWidget {
  const _ShortcutKeycap({
    required this.label,
    required this.accentColor,
    required this.textColor,
    required this.borderColor,
    required this.isDark,
    this.highlighted = false,
  });

  final String label;
  final Color accentColor;
  final Color textColor;
  final Color borderColor;
  final bool isDark;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        color: highlighted
            ? accentColor.withValues(alpha: isDark ? 0.22 : 0.15)
            : textColor.withValues(alpha: isDark ? 0.08 : 0.06),
        border: Border.all(
          color: highlighted
              ? accentColor.withValues(alpha: 0.52)
              : borderColor.withValues(alpha: 0.55),
          width: 0.9,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: textColor,
          fontSize: 11.8,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// 绘制琉璃对话框的双色微光高定描边
class _GlassRimBorderPainter extends CustomPainter {
  const _GlassRimBorderPainter({
    required this.borderRadius,
    required this.baseBorderColor,
    required this.accentColor,
    required this.secondaryColor,
    required this.isDark,
  });

  final double borderRadius;
  final Color baseBorderColor;
  final Color accentColor;
  final Color secondaryColor;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    const double strokeWidth = 1.25;
    final Rect rect = Offset.zero & size;
    final RRect rrect = RRect.fromRectAndRadius(
      rect.deflate(strokeWidth * 0.5),
      Radius.circular(borderRadius - strokeWidth * 0.5),
    );

    // 基础底层描边
    final Paint basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = baseBorderColor.withValues(alpha: isDark ? 0.48 : 0.62);
    canvas.drawRRect(rrect, basePaint);

    // 双色微光渐变描边
    final Paint shimmerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          accentColor.withValues(alpha: isDark ? 0.78 : 0.65),
          secondaryColor.withValues(alpha: isDark ? 0.52 : 0.42),
          accentColor.withValues(alpha: isDark ? 0.35 : 0.28),
        ],
        stops: const <double>[0.0, 0.52, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect, shimmerPaint);
  }

  @override
  bool shouldRepaint(covariant _GlassRimBorderPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.baseBorderColor != baseBorderColor ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.isDark != isDark;
  }
}
