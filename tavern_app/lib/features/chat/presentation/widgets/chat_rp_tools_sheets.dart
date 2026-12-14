import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';
import '../../domain/chat_novel_exporter.dart';
import '../chat_controller.dart';

/// 按角色本地持久化金句书签（SharedPreferences 存储收藏的 messageId 列表）
class ChatBookmarkStore {
  static String _key(String characterId) => 'moyu_chat_bookmarks_v1_$characterId';

  static Future<Set<String>> load(String characterId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(characterId));
      if (raw == null || raw.isEmpty) return <String>{};
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).where((e) => e.isNotEmpty).toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  static Future<void> save(String characterId, Set<String> ids) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(characterId), jsonEncode(ids.toList()));
    } catch (_) {}
  }
}

/// 聊天室内联剧情全文搜索条（支持 Ctrl+F 唤起、实时匹配统计、上下定位跳转与 ESC 关闭）
class ChatInlineSearchBar extends StatelessWidget {
  const ChatInlineSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.matchCount,
    required this.activeMatchOrder,
    required this.accentColor,
    required this.onChanged,
    required this.onPrev,
    required this.onNext,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final int matchCount;
  final int activeMatchOrder;
  final Color accentColor;
  final ValueChanged<String> onChanged;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final hasQuery = controller.text.trim().isNotEmpty;
    final counterLabel = !hasQuery
        ? '输入关键词搜剧情'
        : (matchCount == 0
            ? '无匹配'
            : '${activeMatchOrder + 1} / $matchCount');

    return Container(
      key: const Key('chat_inline_search_bar'),
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated.withOpacityCompat(0.92),
        border: Border(
          bottom: BorderSide(color: accentColor.withOpacityCompat(0.28)),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 17, color: accentColor),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              onSubmitted: (_) => onNext(),
              style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '搜索对话正文、角色台词或伏笔关键词… (Enter 下一处)',
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: tokens.secondaryText.withOpacityCompat(0.75),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            counterLabel,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: matchCount > 0 ? accentColor : tokens.secondaryText,
            ),
          ),
          IconButton(
            tooltip: '上一处匹配',
            visualDensity: VisualDensity.compact,
            onPressed: matchCount > 0 ? onPrev : null,
            icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 19),
          ),
          IconButton(
            tooltip: '下一处匹配',
            visualDensity: VisualDensity.compact,
            onPressed: matchCount > 0 ? onNext : null,
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 19),
          ),
          IconButton(
            tooltip: '关闭搜索 (Esc)',
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded, size: 17),
          ),
        ],
      ),
    );
  }
}

/// 弹窗 1：本剧「金句书签收藏夹」（点击即可定位楼层、复制金句或取消收藏）
Future<void> showChatBookmarksDialog({
  required BuildContext context,
  required String characterName,
  required String userName,
  required List<ChatMessage> messages,
  required Set<String> bookmarkedIds,
  required ValueChanged<String> onJumpToMessage,
  required ValueChanged<String> onRemoveBookmark,
}) async {
  final bookmarked = <(int, ChatMessage)>[];
  for (var i = 0; i < messages.length; i++) {
    if (bookmarkedIds.contains(messages[i].id)) {
      bookmarked.add((i + 1, messages[i]));
    }
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final tokens = ctx.tavernTokens;
      return AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.bookmarks_rounded, color: tokens.accent, size: 21),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '金句书签集 · $characterName (${bookmarked.length})',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          height: bookmarked.isEmpty ? 130 : 380,
          child: bookmarked.isEmpty
              ? Center(
                  child: Text(
                    '还没有收藏金句。\n在桌面端右键任意消息气泡，即可把名场面收藏到这里。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.6,
                      color: tokens.secondaryText,
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: bookmarked.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, idx) {
                    final (floor, msg) = bookmarked[idx];
                    final speaker = msg.role == MessageRole.user
                        ? userName
                        : characterName;
                    final cleaned = ChatNovelExporter.cleanMessageText(
                      msg.content,
                      stripThoughts: true,
                      stripStatusTags: true,
                    );
                    return Material(
                      color: tokens.surfaceElevated.withOpacityCompat(0.85),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: tokens.glassBorder),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () {
                          Navigator.of(ctx).pop();
                          onJumpToMessage(msg.id);
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    '#$floor · $speaker',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.accent,
                                    ),
                                  ),
                                  const Spacer(),
                                  IconButton(
                                    tooltip: '复制金句',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () async {
                                      await Clipboard.setData(
                                          ClipboardData(text: cleaned));
                                      if (ctx.mounted) {
                                        ScaffoldMessenger.of(ctx).showSnackBar(
                                          const SnackBar(
                                              content: Text('已复制此段金句')),
                                        );
                                      }
                                    },
                                    icon: const Icon(
                                        Icons.content_copy_rounded,
                                        size: 16),
                                  ),
                                  IconButton(
                                    tooltip: '移除书签',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () {
                                      onRemoveBookmark(msg.id);
                                      Navigator.of(ctx).pop();
                                    },
                                    icon: const Icon(
                                        Icons.bookmark_remove_rounded,
                                        size: 17),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                cleaned,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.55,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

/// 弹窗 2：一键导出「轻小说电子书」（HTML 精装双主题 / Markdown / 纯净 TXT）
Future<void> showChatNovelExportDialog({
  required BuildContext context,
  required String characterName,
  required String userName,
  required List<ChatMessage> messages,
}) async {
  final titleCtrl = TextEditingController(text: '与$characterName的酒馆夜话');
  var format = NovelExportFormat.html;
  var stripThoughts = true;
  var stripStatus = true;
  var exporting = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final tokens = ctx.tavernTokens;
        return AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Icon(Icons.auto_stories_rounded, color: tokens.accent, size: 22),
              const SizedBox(width: 8),
              const Text(
                '导出轻小说电子书',
                style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: '电子书标题',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '选择导出格式（共 ${messages.length} 幕对话）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final fmt in NovelExportFormat.values)
                      ChoiceChip(
                        label: Text(fmt.label,
                            style: const TextStyle(fontSize: 12.5)),
                        selected: format == fmt,
                        onSelected: (_) => setState(() => format = fmt),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '自动清洗思维链（<think> / <思考>）',
                        style: TextStyle(
                            fontSize: 13, color: tokens.primaryText),
                      ),
                    ),
                    Switch.adaptive(
                      value: stripThoughts,
                      onChanged: (v) => setState(() => stripThoughts = v),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '自动清洗状态栏隐藏标签',
                        style: TextStyle(
                            fontSize: 13, color: tokens.primaryText),
                      ),
                    ),
                    Switch.adaptive(
                      value: stripStatus,
                      onChanged: (v) => setState(() => stripStatus = v),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: exporting ? null : () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: exporting
                  ? null
                  : () async {
                      setState(() => exporting = true);
                      try {
                        final saved = await ChatNovelExporter.exportNovel(
                          format: format,
                          bookTitle: titleCtrl.text.trim().isEmpty
                              ? '与$characterName的故事'
                              : titleCtrl.text.trim(),
                          characterName: characterName,
                          userName: userName,
                          messages: messages,
                          stripThoughts: stripThoughts,
                          stripStatusTags: stripStatus,
                        );
                        if (ctx.mounted) {
                          Navigator.of(ctx).pop();
                          if (saved != null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('已导出轻小说：$saved')),
                            );
                          }
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setState(() => exporting = false);
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(content: Text('导出失败：$e')),
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text(exporting ? '正在生成…' : '立即导出'),
            ),
          ],
        );
      },
    ),
  );
  titleCtrl.dispose();
}

/// 弹窗 3：Galgame「剧情存档点 / 多世界线分支」（云同步 + 读档自动留底备份）
Future<void> showChatCheckpointsDialog({
  required BuildContext context,
  required String characterName,
  required ChatSessionController controller,
  String? prefillUpToMessageId,
  int? prefillFloor,
}) async {
  final titleCtrl = TextEditingController(
    text: prefillFloor != null ? '第 $prefillFloor 幕分支存档' : '',
  );
  final noteCtrl = TextEditingController();
  List<ChatCheckpointSummary> items = const <ChatCheckpointSummary>[];
  var loading = true;
  var busy = false;
  String? errorText;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final tokens = ctx.tavernTokens;

        Future<void> reload() async {
          setState(() {
            loading = true;
            errorText = null;
          });
          try {
            final list = await controller.listCheckpoints();
            if (ctx.mounted) {
              setState(() {
                items = list;
                loading = false;
              });
            }
          } catch (e) {
            if (ctx.mounted) {
              setState(() {
                errorText = e.toString();
                loading = false;
              });
            }
          }
        }

        if (loading && items.isEmpty && errorText == null) {
          Future.microtask(reload);
        }

        return AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Icon(Icons.flag_rounded, color: tokens.accent, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '剧情存档 / 多世界线 · $characterName',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 520,
            height: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(
                  color: tokens.accent.withOpacityCompat(0.08),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: tokens.accent.withOpacityCompat(0.28)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          prefillFloor != null
                              ? '在此楼层（第 $prefillFloor 幕）新建命名存档点'
                              : '将当前剧情进度保存为命名存档点（SL 多世界线）',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: titleCtrl,
                                decoration: const InputDecoration(
                                  hintText: '存档名，如：表白前 / 黑化分叉',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2,
                              child: TextField(
                                controller: noteCtrl,
                                decoration: const InputDecoration(
                                  hintText: '备注（选填）',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: busy
                                  ? null
                                  : () async {
                                      setState(() => busy = true);
                                      try {
                                        await controller.createCheckpoint(
                                          title: titleCtrl.text.trim().isEmpty
                                              ? '剧情存档 ${items.length + 1}'
                                              : titleCtrl.text.trim(),
                                          note: noteCtrl.text.trim(),
                                          upToMessageId: prefillUpToMessageId,
                                        );
                                        titleCtrl.clear();
                                        noteCtrl.clear();
                                        await reload();
                                      } catch (e) {
                                        if (ctx.mounted) {
                                          ScaffoldMessenger.of(ctx)
                                              .showSnackBar(
                                            SnackBar(content: Text('存档失败：$e')),
                                          );
                                        }
                                      } finally {
                                        if (ctx.mounted) {
                                          setState(() => busy = false);
                                        }
                                      }
                                    },
                              child: const Text('存一档'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '已存世界线（读档时会自动备份当前进度，绝不覆盖丢失原剧情）',
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: loading
                      ? const Center(child: CircularProgressIndicator())
                      : errorText != null
                          ? Center(
                              child: Text(
                                '读取存档失败：$errorText',
                                style: const TextStyle(color: Colors.redAccent),
                              ),
                            )
                          : items.isEmpty
                              ? Center(
                                  child: Text(
                                    '还没有剧情存档。\n在关键抉择前点上方「存一档」，就能随时开启平行世界线！',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.6,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                )
                              : ListView.separated(
                                  itemCount: items.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 8),
                                  itemBuilder: (_, idx) {
                                    final cp = items[idx];
                                    return Material(
                                      color: tokens.surfaceElevated
                                          .withOpacityCompat(0.86),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        side: BorderSide(
                                            color: tokens.glassBorder),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    cp.title,
                                                    style: TextStyle(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: tokens.primaryText,
                                                    ),
                                                  ),
                                                ),
                                                Text(
                                                  '${cp.messageCount} 幕',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                    color: tokens.accent,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (cp.note.isNotEmpty) ...[
                                              const SizedBox(height: 3),
                                              Text(
                                                cp.note,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: tokens.secondaryText,
                                                ),
                                              ),
                                            ],
                                            if (cp.previewText.isNotEmpty) ...[
                                              const SizedBox(height: 5),
                                              Text(
                                                cp.previewText,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  height: 1.45,
                                                  color: tokens.primaryText
                                                      .withOpacityCompat(0.82),
                                                ),
                                              ),
                                            ],
                                            const SizedBox(height: 8),
                                            Row(
                                              children: [
                                                Text(
                                                  cp.createdAt.length >= 16
                                                      ? cp.createdAt
                                                          .substring(0, 16)
                                                          .replaceFirst('T', ' ')
                                                      : cp.createdAt,
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    color: tokens.secondaryText,
                                                  ),
                                                ),
                                                const Spacer(),
                                                TextButton.icon(
                                                  onPressed: busy
                                                      ? null
                                                      : () async {
                                                          setState(
                                                              () => busy = true);
                                                          try {
                                                            await controller
                                                                .deleteCheckpoint(
                                                                    cp.id);
                                                            await reload();
                                                          } finally {
                                                            if (ctx.mounted) {
                                                              setState(() =>
                                                                  busy = false);
                                                            }
                                                          }
                                                        },
                                                  icon: const Icon(
                                                      Icons.delete_outline,
                                                      size: 15),
                                                  label: const Text('删除',
                                                      style: TextStyle(
                                                          fontSize: 12)),
                                                ),
                                                const SizedBox(width: 4),
                                                FilledButton.tonalIcon(
                                                  onPressed: busy
                                                      ? null
                                                      : () async {
                                                          setState(
                                                              () => busy = true);
                                                          try {
                                                            await controller
                                                                .restoreCheckpoint(
                                                                    cp.id);
                                                            if (ctx.mounted) {
                                                              Navigator.of(ctx)
                                                                  .pop();
                                                              ScaffoldMessenger
                                                                      .of(context)
                                                                  .showSnackBar(
                                                                SnackBar(
                                                                  content: Text(
                                                                    '已切换至世界线「${cp.title}」（已自动留存原进度备份）',
                                                                  ),
                                                                ),
                                                              );
                                                            }
                                                          } catch (e) {
                                                            if (ctx.mounted) {
                                                              setState(() =>
                                                                  busy = false);
                                                              ScaffoldMessenger
                                                                      .of(ctx)
                                                                  .showSnackBar(
                                                                SnackBar(
                                                                  content: Text(
                                                                      '读档失败：$e'),
                                                                ),
                                                              );
                                                            }
                                                          }
                                                        },
                                                  icon: const Icon(
                                                      Icons.restore_rounded,
                                                      size: 16),
                                                  label: const Text('读取此世界线',
                                                      style: TextStyle(
                                                          fontSize: 12)),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
  titleCtrl.dispose();
  noteCtrl.dispose();
}
