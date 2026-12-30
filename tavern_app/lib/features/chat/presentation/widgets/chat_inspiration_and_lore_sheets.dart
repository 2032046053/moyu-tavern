import 'package:flutter/material.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';

/// 卡文灵感建议条目（由后端或本地上下文生成）
@immutable
class ReplySuggestionItem {
  const ReplySuggestionItem({
    required this.style,
    required this.text,
  });

  final String style;
  final String text;

  factory ReplySuggestionItem.fromJson(Map<String, dynamic> json) {
    return ReplySuggestionItem(
      style: (json['style'] ?? '灵感回复').toString(),
      text: (json['text'] ?? '').toString(),
    );
  }
}

/// 聊天气泡上的轻量「📖 命中 N 条设定」世界书透视胶囊徽章
class WorldbookHitsBadge extends StatelessWidget {
  const WorldbookHitsBadge({
    super.key,
    required this.hits,
    required this.accentColor,
    required this.onTap,
  });

  final List<WorldbookHitItem> hits;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (hits.isEmpty) return const SizedBox.shrink();
    final tokens = context.tavernTokens;
    final dynamicCount = hits.where((h) => !h.isStatic).length;
    final totalTokens = hits.fold<int>(0, (sum, h) => sum + h.tokens);
    final label = dynamicCount > 0
        ? '命中 ${hits.length} 条设定（动态 $dynamicCount）'
        : '常驻 ${hits.length} 条设定';
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
        decoration: BoxDecoration(
          color: accentColor.withValues(alpha: tokens.isDark ? 0.16 : 0.10),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: accentColor.withValues(alpha: 0.34),
            width: 0.85,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_stories_rounded, size: 12.5, color: accentColor),
            const SizedBox(width: 4),
            Text(
              totalTokens > 0 ? '$label · ~$totalTokens tok' : label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: accentColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出本轮世界书实时命中透视详情窗（区分动态关键词触发 vs 静态常驻加载）
Future<void> showWorldbookHitsDialog(
  BuildContext context, {
  required List<WorldbookHitItem> hits,
  required Color accentColor,
}) async {
  final tokens = context.tavernTokens;
  final dynamicHits = hits.where((h) => !h.isStatic).toList();
  final staticHits = hits.where((h) => h.isStatic).toList();
  final totalTokens = hits.fold<int>(0, (sum, h) => sum + h.tokens);

  await showDialog<void>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      backgroundColor: tokens.surfaceElevated,
      title: Row(
        children: [
          Icon(Icons.auto_stories_rounded, color: accentColor, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '本轮世界书命中透视（${hits.length} 条 · ~$totalTokens tok）',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (dynamicHits.isNotEmpty) ...[
                Text(
                  '🟢 动态关键词唤醒（${dynamicHits.length} 条）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: accentColor,
                  ),
                ),
                const SizedBox(height: 6),
                for (final h in dynamicHits) _HitEntryTile(item: h, accent: accentColor),
                const SizedBox(height: 12),
              ],
              if (staticHits.isNotEmpty) ...[
                Text(
                  '🔵 静态常驻加载（${staticHits.length} 条）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 6),
                for (final h in staticHits) _HitEntryTile(item: h, accent: accentColor),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogCtx).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

class _HitEntryTile extends StatelessWidget {
  const _HitEntryTile({required this.item, required this.accent});

  final WorldbookHitItem item;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: tokens.scaffoldBg.withValues(alpha: tokens.isDark ? 0.45 : 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: tokens.glassBorder.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  item.bookTitle.isNotEmpty
                      ? '《${item.bookTitle}》${item.title}'
                      : item.title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
              ),
              if (item.tokens > 0)
                Text(
                  '~${item.tokens} tok',
                  style: TextStyle(fontSize: 11, color: tokens.secondaryText),
                ),
            ],
          ),
          if (item.matchedKeyword.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              item.isStatic
                  ? '触发方式：常驻设定'
                  : item.triggerMode == 'recursion'
                      ? '递归唤醒：「${item.matchedKeyword}」${item.triggerSource.isNotEmpty ? ' · ${item.triggerSource}' : ''}'
                      : '命中关键词：「${item.matchedKeyword}」${item.triggerSource.isNotEmpty ? ' · ${item.triggerSource}' : ''}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: item.isStatic ? tokens.secondaryText : accent,
              ),
            ),
          ],
          if (item.excerpt.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              item.excerpt,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: tokens.secondaryText,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 弹出「卡文灵感助手」对话窗：展示 3 条不同风格（温柔互动 / 推进剧情 / 整活反差）回复建议
Future<void> showReplySuggestionsDialog(
  BuildContext context, {
  required String characterName,
  required Color accentColor,
  required Future<List<ReplySuggestionItem>> Function() onFetchSuggestions,
  required ValueChanged<String> onFillInput,
  required ValueChanged<String> onSendDirectly,
}) async {
  await showDialog<void>(
    context: context,
    builder: (dialogCtx) => _ReplySuggestionsDialog(
      characterName: characterName,
      accentColor: accentColor,
      onFetchSuggestions: onFetchSuggestions,
      onFillInput: (text) {
        Navigator.of(dialogCtx).pop();
        onFillInput(text);
      },
      onSendDirectly: (text) {
        Navigator.of(dialogCtx).pop();
        onSendDirectly(text);
      },
    ),
  );
}

class _ReplySuggestionsDialog extends StatefulWidget {
  const _ReplySuggestionsDialog({
    required this.characterName,
    required this.accentColor,
    required this.onFetchSuggestions,
    required this.onFillInput,
    required this.onSendDirectly,
  });

  final String characterName;
  final Color accentColor;
  final Future<List<ReplySuggestionItem>> Function() onFetchSuggestions;
  final ValueChanged<String> onFillInput;
  final ValueChanged<String> onSendDirectly;

  @override
  State<_ReplySuggestionsDialog> createState() =>
      _ReplySuggestionsDialogState();
}

class _ReplySuggestionsDialogState extends State<_ReplySuggestionsDialog> {
  bool _loading = true;
  String? _error;
  List<ReplySuggestionItem> _items = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.onFetchSuggestions();
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      backgroundColor: tokens.surfaceElevated,
      title: Row(
        children: [
          Icon(Icons.auto_awesome_rounded, color: widget.accentColor, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '卡文灵感助手 · 与「${widget.characterName}」续写',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ),
          IconButton(
            tooltip: '换一批灵感',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded, size: 19),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2.5),
                    SizedBox(height: 12),
                    Text('正在结合最近剧情构思 3 条不同风格回复…'),
                  ],
                ),
              )
            : _error != null
                ? Text(_error!, style: TextStyle(color: tokens.secondaryText))
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final item in _items)
                          Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: tokens.scaffoldBg.withValues(
                                alpha: tokens.isDark ? 0.45 : 0.72,
                              ),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: widget.accentColor.withValues(alpha: 0.30),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: widget.accentColor
                                        .withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    item.style,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: widget.accentColor,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  item.text,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    height: 1.5,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    TextButton(
                                      onPressed: () =>
                                          widget.onFillInput(item.text),
                                      child: const Text('填入输入框'),
                                    ),
                                    const SizedBox(width: 6),
                                    FilledButton.tonal(
                                      onPressed: () =>
                                          widget.onSendDirectly(item.text),
                                      child: const Text('直接发送'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}


/// 聊天气泡上的轻量「回忆命中 N 条」长期/语义记忆透视胶囊徽章
class MemoryHitsBadge extends StatelessWidget {
  const MemoryHitsBadge({
    super.key,
    required this.hits,
    required this.accentColor,
    required this.onTap,
  });

  final List<MemoryHitItem> hits;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (hits.isEmpty) return const SizedBox.shrink();
    final tokens = context.tavernTokens;
    final badgeColor = Color.lerp(accentColor, const Color(0xFF7C69EF), 0.45) ?? accentColor;
    final semanticCount = hits.where((h) => h.source == 'semantic').length;
    final label = semanticCount > 0
        ? '回忆命中 ${hits.length} 条（语义 $semanticCount）'
        : '回忆命中 ${hits.length} 条';
    return InkWell(
      key: const Key('memory_hits_badge'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
        decoration: BoxDecoration(
          color: badgeColor.withValues(alpha: tokens.isDark ? 0.16 : 0.10),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: badgeColor.withValues(alpha: 0.34),
            width: 0.85,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.psychology_alt_rounded, size: 12.5, color: badgeColor),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: badgeColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出本轮语义与滚动记忆召回详情窗
Future<void> showMemoryHitsDialog(
  BuildContext context, {
  required List<MemoryHitItem> hits,
  required Color accentColor,
}) async {
  final tokens = context.tavernTokens;
  final badgeColor = Color.lerp(accentColor, const Color(0xFF7C69EF), 0.45) ?? accentColor;
  await showDialog<void>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      key: const Key('memory_hits_dialog'),
      backgroundColor: tokens.surfaceElevated,
      title: Row(
        children: [
          Icon(Icons.psychology_alt_rounded, color: badgeColor, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '本轮记忆召回透视（${hits.length} 条）',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: hits.map((h) {
              final roleName = h.role == 'user'
                  ? '玩家'
                  : (h.role == 'system' ? '摘要' : '角色');
              final scoreText = h.score != null
                  ? ' · 相似度 ${(h.score! * 100).toStringAsFixed(0)}%'
                  : '';
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: tokens.primaryText.withValues(alpha: 0.045),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.glassBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${h.sourceLabel} · $roleName$scoreText',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: badgeColor,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      h.excerpt,
                      style: TextStyle(
                        fontSize: 12.6,
                        color: tokens.primaryText,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogCtx),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
