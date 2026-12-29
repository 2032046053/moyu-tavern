import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';
import '../../domain/chat_novel_exporter.dart';
import '../../domain/chat_studio_models.dart';
import '../chat_controller.dart';

/// 按角色本地持久化金句书签（SharedPreferences 存储收藏的 messageId 列表 + 可选自定义短标题）
class ChatBookmarkStore {
  static String _key(String characterId) => 'moyu_chat_bookmarks_v1_$characterId';
  static String _notesKey(String characterId) =>
      'moyu_chat_bookmark_notes_v1_$characterId';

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

  static Future<Map<String, String>> loadNotes(String characterId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_notesKey(characterId));
      if (raw == null || raw.isEmpty) return <String, String>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry(k.toString(), (v ?? '').toString().trim()),
        )..removeWhere((_, v) => v.isEmpty);
      }
    } catch (_) {}
    return <String, String>{};
  }

  static Future<void> saveNote(
    String characterId,
    String messageId,
    String note,
  ) async {
    try {
      final notes = await loadNotes(characterId);
      final clean = note.trim();
      if (clean.isEmpty) {
        notes.remove(messageId);
      } else {
        notes[messageId] = clean.length > 36 ? clean.substring(0, 36) : clean;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_notesKey(characterId), jsonEncode(notes));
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

/// 弹窗 1：本剧「剧情书签 & 回溯传送门」（支持自定义书签标题、一键跳楼、从此书签开平行世界线、生成名场面金句卡片）
Future<void> showChatBookmarksDialog({
  required BuildContext context,
  required String characterName,
  required String userName,
  required List<ChatMessage> messages,
  required Set<String> bookmarkedIds,
  required ValueChanged<String> onJumpToMessage,
  required ValueChanged<String> onRemoveBookmark,
  String? characterId,
  void Function(String messageId, int floor)? onForkFromBookmark,
  void Function(ChatMessage message)? onOpenQuotePoster,
}) async {
  final bookmarked = <(int, ChatMessage)>[];
  for (var i = 0; i < messages.length; i++) {
    if (bookmarkedIds.contains(messages[i].id)) {
      bookmarked.add((i + 1, messages[i]));
    }
  }
  final initialNotes = (characterId != null && characterId.isNotEmpty)
      ? await ChatBookmarkStore.loadNotes(characterId)
      : <String, String>{};
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (ctx) => _ChatBookmarksDialogBody(
      characterId: characterId,
      characterName: characterName,
      userName: userName,
      bookmarked: bookmarked,
      initialNotes: initialNotes,
      onJumpToMessage: onJumpToMessage,
      onRemoveBookmark: onRemoveBookmark,
      onForkFromBookmark: onForkFromBookmark,
      onOpenQuotePoster: onOpenQuotePoster,
    ),
  );
}

class _ChatBookmarksDialogBody extends StatefulWidget {
  const _ChatBookmarksDialogBody({
    this.characterId,
    required this.characterName,
    required this.userName,
    required this.bookmarked,
    required this.initialNotes,
    required this.onJumpToMessage,
    required this.onRemoveBookmark,
    this.onForkFromBookmark,
    this.onOpenQuotePoster,
  });

  final String? characterId;
  final String characterName;
  final String userName;
  final List<(int, ChatMessage)> bookmarked;
  final Map<String, String> initialNotes;
  final ValueChanged<String> onJumpToMessage;
  final ValueChanged<String> onRemoveBookmark;
  final void Function(String messageId, int floor)? onForkFromBookmark;
  final void Function(ChatMessage message)? onOpenQuotePoster;

  @override
  State<_ChatBookmarksDialogBody> createState() =>
      _ChatBookmarksDialogBodyState();
}

class _ChatBookmarksDialogBodyState extends State<_ChatBookmarksDialogBody> {
  late final Map<String, String> _notes = Map<String, String>.from(
    widget.initialNotes,
  );
  late final List<(int, ChatMessage)> _items = List<(int, ChatMessage)>.from(
    widget.bookmarked,
  );

  Future<void> _editBookmarkNote(String messageId) async {
    final current = _notes[messageId] ?? '';
    final updated = await showDialog<String>(
      context: context,
      builder: (_) => _BookmarkNoteEditDialog(initialText: current),
    );
    if (updated == null || !mounted) return;
    final clean = updated.trim();
    setState(() {
      if (clean.isEmpty) {
        _notes.remove(messageId);
      } else {
        _notes[messageId] = clean;
      }
    });
    if (widget.characterId != null && widget.characterId!.isNotEmpty) {
      await ChatBookmarkStore.saveNote(widget.characterId!, messageId, clean);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.bookmarks_rounded, color: tokens.accent, size: 21),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '剧情书签与传送门 · ${widget.characterName} (${_items.length})',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 500,
        height: _items.isEmpty ? 130 : 410,
        child: _items.isEmpty
            ? Center(
                child: Text(
                  '还没有插下剧情书签。\n长按或右键任意名场面消息，即可收藏到这里随时一键跳楼或分叉新世界线。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.6,
                    color: tokens.secondaryText,
                  ),
                ),
              )
            : ListView.separated(
                itemCount: _items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, idx) {
                  final (floor, msg) = _items[idx];
                  final speaker = msg.role == MessageRole.user
                      ? widget.userName
                      : widget.characterName;
                  final cleaned = ChatNovelExporter.cleanMessageText(
                    msg.content,
                    stripThoughts: true,
                    stripStatusTags: true,
                  );
                  final customTitle = _notes[msg.id] ?? '';
                  return Material(
                    color: tokens.surfaceElevated.withOpacityCompat(0.85),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(color: tokens.glassBorder),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onJumpToMessage(msg.id);
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    customTitle.isNotEmpty
                                        ? '🔖 $customTitle  (#$floor · $speaker)'
                                        : '#$floor · $speaker',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.accent,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '命名此书签',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _editBookmarkNote(msg.id),
                                  icon: const Icon(
                                    Icons.edit_note_rounded,
                                    size: 17,
                                  ),
                                ),
                                if (widget.onOpenQuotePoster != null)
                                  IconButton(
                                    tooltip: '生成名场面金句卡片',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onOpenQuotePoster!(msg);
                                    },
                                    icon: const Icon(
                                      Icons.auto_awesome_mosaic_rounded,
                                      size: 16,
                                    ),
                                  ),
                                if (widget.onForkFromBookmark != null)
                                  IconButton(
                                    tooltip: '从此书签开启新世界线',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onForkFromBookmark!(msg.id, floor);
                                    },
                                    icon: const Icon(
                                      Icons.call_split_rounded,
                                      size: 16,
                                    ),
                                  ),
                                IconButton(
                                  tooltip: '复制金句',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(text: cleaned),
                                    );
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text('已复制此段金句'),
                                        ),
                                      );
                                    }
                                  },
                                  icon: const Icon(
                                    Icons.content_copy_rounded,
                                    size: 16,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '移除书签',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () {
                                    widget.onRemoveBookmark(msg.id);
                                    setState(() => _items.removeAt(idx));
                                  },
                                  icon: const Icon(
                                    Icons.bookmark_remove_rounded,
                                    size: 17,
                                  ),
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _BookmarkNoteEditDialog extends StatefulWidget {
  const _BookmarkNoteEditDialog({required this.initialText});

  final String initialText;

  @override
  State<_BookmarkNoteEditDialog> createState() =>
      _BookmarkNoteEditDialogState();
}

class _BookmarkNoteEditDialogState extends State<_BookmarkNoteEditDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('给剧情书签起个短标题'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLength: 36,
        decoration: const InputDecoration(
          hintText: '例如：雨夜第一次表白、密室反转线索…',
        ),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          child: const Text('保存标题'),
        ),
      ],
    );
  }
}

/// 弹窗 2：一键全量导出「轻小说电子书 / SillyTavern 存档」（自动从云端拉取全部历史，支持多世界线与自定义幕数区间）
Future<void> showChatNovelExportDialog({
  required BuildContext context,
  required String characterName,
  required String userName,
  required List<ChatMessage> messages,
  int? totalMessages,
  Future<ChatFullExportPayload?> Function({String? worldlineId})?
      onLoadFullExport,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _ChatNovelExportDialog(
      characterName: characterName,
      userName: userName,
      loadedMessages: messages,
      hintTotalMessages: totalMessages ?? messages.length,
      onLoadFullExport: onLoadFullExport,
    ),
  );
}

class _ChatNovelExportDialog extends StatefulWidget {
  const _ChatNovelExportDialog({
    required this.characterName,
    required this.userName,
    required this.loadedMessages,
    required this.hintTotalMessages,
    this.onLoadFullExport,
  });

  final String characterName;
  final String userName;
  final List<ChatMessage> loadedMessages;
  final int hintTotalMessages;
  final Future<ChatFullExportPayload?> Function({String? worldlineId})?
      onLoadFullExport;

  @override
  State<_ChatNovelExportDialog> createState() => _ChatNovelExportDialogState();
}

class _ChatNovelExportDialogState extends State<_ChatNovelExportDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _startFloorCtrl;
  late final TextEditingController _endFloorCtrl;

  NovelExportFormat _format = NovelExportFormat.html;
  bool _stripThoughts = true;
  bool _stripStatus = true;
  bool _includeSceneMeta = false;
  bool _useCustomRange = false;
  bool _loadingCloud = false;
  bool _exporting = false;
  String? _loadError;

  ChatFullExportPayload? _fullPayload;
  String? _selectedWorldlineId;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: '与${widget.characterName}的酒馆夜话');
    _startFloorCtrl = TextEditingController(text: '1');
    final initTotal = widget.hintTotalMessages > widget.loadedMessages.length
        ? widget.hintTotalMessages
        : widget.loadedMessages.length;
    _endFloorCtrl = TextEditingController(
      text: initTotal > 0 ? '$initTotal' : '1',
    );
    if (widget.onLoadFullExport != null) {
      _loadFullData();
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _startFloorCtrl.dispose();
    _endFloorCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadFullData({String? worldlineId}) async {
    final loader = widget.onLoadFullExport;
    if (loader == null) return;
    setState(() {
      _loadingCloud = true;
      _loadError = null;
    });
    try {
      final res = await loader(worldlineId: worldlineId);
      if (!mounted) return;
      setState(() {
        _fullPayload = res;
        _selectedWorldlineId = res?.selectedWorldlineId ?? worldlineId;
        _loadingCloud = false;
        final total = res?.totalMessages ?? widget.loadedMessages.length;
        if (!_useCustomRange && total > 0) {
          _startFloorCtrl.text = '1';
          _endFloorCtrl.text = '$total';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCloud = false;
        _loadError = '云端拉取全量剧情失败，将尝试重试或使用已加载记录：$e';
      });
    }
  }

  int get _effectiveTotalMessages {
    final full = _fullPayload;
    if (full != null) return full.totalMessages;
    return widget.hintTotalMessages > widget.loadedMessages.length
        ? widget.hintTotalMessages
        : widget.loadedMessages.length;
  }

  Future<void> _handleExport() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _loadError = null;
    });
    try {
      ChatFullExportPayload? payload = _fullPayload;
      if (widget.onLoadFullExport != null && payload == null) {
        payload = await widget.onLoadFullExport!(
          worldlineId: _selectedWorldlineId,
        );
        if (!mounted) return;
        _fullPayload = payload;
      }
      final exportMsgs = payload?.messages ?? widget.loadedMessages;
      final exportVols = payload?.volumes;
      final effectiveCharName = (payload?.characterName.trim().isNotEmpty ?? false)
          ? payload!.characterName
          : widget.characterName;
      final effectiveUserName = (payload?.playerName.trim().isNotEmpty ?? false)
          ? payload!.playerName
          : widget.userName;

      int? startFloor;
      int? endFloor;
      final isMultiVol =
          _selectedWorldlineId == 'all' && (exportVols?.length ?? 0) > 1;
      if (_useCustomRange && !isMultiVol && exportMsgs.isNotEmpty) {
        final rawStart = int.tryParse(_startFloorCtrl.text.trim()) ?? 1;
        final rawEnd =
            int.tryParse(_endFloorCtrl.text.trim()) ?? exportMsgs.length;
        final clampedStart = rawStart.clamp(1, exportMsgs.length);
        final clampedEnd = rawEnd.clamp(clampedStart, exportMsgs.length);
        startFloor = clampedStart;
        endFloor = clampedEnd;
      }

      final exportedCount = (startFloor != null && endFloor != null)
          ? (endFloor - startFloor + 1)
          : exportMsgs.length;

      final saved = await ChatNovelExporter.exportNovel(
        format: _format,
        bookTitle: _titleCtrl.text.trim().isEmpty
            ? '与$effectiveCharName的故事'
            : _titleCtrl.text.trim(),
        characterName: effectiveCharName,
        userName: effectiveUserName,
        messages: exportMsgs,
        volumes: isMultiVol ? exportVols : null,
        startFloor: startFloor,
        endFloor: endFloor,
        stripThoughts: _stripThoughts,
        stripStatusTags: _stripStatus,
        includeSceneMeta: _includeSceneMeta,
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop();
      if (saved != null) {
        final label = _format == NovelExportFormat.sillyTavernJsonl
            ? '已导出 SillyTavern 完整存档（共 $exportedCount 幕）'
            : '已导出轻小说（共 $exportedCount 幕）';
        messenger?.showSnackBar(
          SnackBar(content: Text('$label：$saved')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _exporting = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final worldlines = _fullPayload?.worldlines ?? const <WorldlineNodeModel>[];
    final hasMultipleWorldlines = worldlines.length > 1;
    final isAllWorldlines = _selectedWorldlineId == 'all';
    final total = _effectiveTotalMessages;
    final loaded = widget.loadedMessages.length;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.auto_stories_rounded, color: tokens.accent, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '导出轻小说 / 完整剧情存档',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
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
            children: [
              // 全量云端同步状态条
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(
                    tokens.isDark ? 0.14 : 0.08,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(0.28),
                  ),
                ),
                child: Row(
                  children: [
                    if (_loadingCloud)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: tokens.accent,
                        ),
                      )
                    else
                      Icon(
                        Icons.cloud_done_rounded,
                        size: 16,
                        color: tokens.accent,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _loadingCloud
                            ? '正在从云端同步全部 $total 幕完整剧情…'
                            : (_fullPayload != null
                                ? '已就绪全量剧情：共 $total 幕${loaded < total ? '（已自动补齐未加载的 ${total - loaded} 幕早期剧情）' : ''}'
                                : '共 $total 幕剧情，点击导出将自动拉取全部楼层'),
                        style: TextStyle(
                          fontSize: 12.2,
                          height: 1.4,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_loadError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _loadError!,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _titleCtrl,
                decoration: const InputDecoration(
                  labelText: '电子书 / 文件标题',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (hasMultipleWorldlines) ...[
                const SizedBox(height: 12),
                Text(
                  '选择导出世界线',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  value: _selectedWorldlineId ??
                      _fullPayload?.activeWorldlineId ??
                      'main',
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  items: [
                    for (final wl in worldlines)
                      DropdownMenuItem<String>(
                        value: wl.id,
                        child: Text(
                          '${wl.isActive ? "★ " : ""}${wl.name}（${wl.messageCount} 幕）',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    DropdownMenuItem<String>(
                      value: 'all',
                      child: Text(
                        '📚 全部 ${worldlines.length} 条世界线合集（分卷导出）',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: tokens.accent,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (_loadingCloud || _exporting)
                      ? null
                      : (v) {
                          if (v == null || v == _selectedWorldlineId) return;
                          _loadFullData(worldlineId: v);
                        },
                ),
              ],
              const SizedBox(height: 14),
              Text(
                '选择导出格式（共 $total 幕对话）',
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
                      selected: _format == fmt,
                      onSelected: (_) => setState(() => _format = fmt),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (!isAllWorldlines && total > 1) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '自定义导出幕数区间（默认导出全部 $total 幕）',
                        style: TextStyle(
                          fontSize: 12.8,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Switch.adaptive(
                      value: _useCustomRange,
                      onChanged: (v) => setState(() {
                        _useCustomRange = v;
                        if (v && total > 0) {
                          if (_startFloorCtrl.text.trim().isEmpty) {
                            _startFloorCtrl.text = '1';
                          }
                          if (_endFloorCtrl.text.trim().isEmpty) {
                            _endFloorCtrl.text = '$total';
                          }
                        }
                      }),
                    ),
                  ],
                ),
                if (_useCustomRange) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _startFloorCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '起始幕数',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Text('~'),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _endFloorCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: '结束幕数（上限 $total）',
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ],
              if (_format == NovelExportFormat.sillyTavernJsonl)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.accent.withOpacityCompat(
                      tokens.isDark ? 0.14 : 0.08,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: tokens.accent.withOpacityCompat(0.32),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.sync_alt_rounded,
                          size: 16, color: tokens.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '全量无损保留全部楼层、所有候选分支 (swipes)、群聊角色名与时间戳，可直接导入 SillyTavern 或本酒馆继续游玩。',
                          style: TextStyle(
                            fontSize: 12.2,
                            height: 1.45,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '自动清洗思维链（<think> / <思考> 等）',
                        style:
                            TextStyle(fontSize: 13, color: tokens.primaryText),
                      ),
                    ),
                    Switch.adaptive(
                      value: _stripThoughts,
                      onChanged: (v) => setState(() => _stripThoughts = v),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '自动清洗状态栏与系统隐藏标签',
                        style:
                            TextStyle(fontSize: 13, color: tokens.primaryText),
                      ),
                    ),
                    Switch.adaptive(
                      value: _stripStatus,
                      onChanged: (v) => setState(() => _stripStatus = v),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '在每幕标题保留时间 / 地点场景标注',
                        style:
                            TextStyle(fontSize: 13, color: tokens.primaryText),
                      ),
                    ),
                    Switch.adaptive(
                      value: _includeSceneMeta,
                      onChanged: (v) => setState(() => _includeSceneMeta = v),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _exporting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: (_exporting || _loadingCloud) ? null : _handleExport,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: Text(_exporting
              ? '正在导出…'
              : (_loadingCloud ? '拉取剧情中…' : '立即导出全部')),
        ),
      ],
    );
  }
}

/// 弹窗 2B：导入 SillyTavern `.jsonl` / JSON 聊天记录（默认新建世界线，零损保留全部分支）
Future<bool> showImportChatJsonlDialog({
  required BuildContext context,
  required String characterName,
  required Future<({bool ok, int importedCount, int swipeCount, String message})>
      Function({
    required String content,
    required String mode,
    required String worldlineName,
    required String filename,
  }) onImport,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _ImportChatJsonlDialog(
      characterName: characterName,
      onImport: onImport,
    ),
  );
  return result == true;
}

class _ImportChatJsonlDialog extends StatefulWidget {
  const _ImportChatJsonlDialog({
    required this.characterName,
    required this.onImport,
  });

  final String characterName;
  final Future<({bool ok, int importedCount, int swipeCount, String message})>
      Function({
    required String content,
    required String mode,
    required String worldlineName,
    required String filename,
  }) onImport;

  @override
  State<_ImportChatJsonlDialog> createState() => _ImportChatJsonlDialogState();
}

class _ImportChatJsonlDialogState extends State<_ImportChatJsonlDialog> {
  final TextEditingController _rawCtrl = TextEditingController();
  final TextEditingController _nameCtrl = TextEditingController();
  String _selectedMode = 'new_worldline';
  String _pickedFileName = '';
  JsonlImportPreview? _preview;
  bool _importing = false;
  String? _errorMsg;

  @override
  void dispose() {
    _rawCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  void _updateRaw(String text, {String? fileName}) {
    final parsed = ChatNovelExporter.previewJsonlStats(text);
    setState(() {
      if (fileName != null) _pickedFileName = fileName;
      _preview = parsed;
      _errorMsg = text.trim().isNotEmpty && parsed == null
          ? '未识别到有效对话楼层，请确认为 SillyTavern .jsonl 或标准 JSON 聊天记录'
          : null;
    });
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jsonl', 'json', 'txt'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final file = picked.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        setState(() => _errorMsg = '读取文件内容失败，请重试');
        return;
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      _rawCtrl.text = text;
      _updateRaw(text, fileName: file.name);
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = '选择文件失败：$e');
      }
    }
  }

  Future<void> _confirmImport() async {
    if (_importing || _preview == null) return;
    setState(() {
      _importing = true;
      _errorMsg = null;
    });
    final res = await widget.onImport(
      content: _rawCtrl.text,
      mode: _selectedMode,
      worldlineName: _nameCtrl.text.trim(),
      filename: _pickedFileName,
    );
    if (!mounted) return;
    if (res.ok) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop(true);
      messenger?.showSnackBar(SnackBar(content: Text(res.message)));
    } else {
      setState(() {
        _importing = false;
        _errorMsg = res.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      key: const Key('import_chat_jsonl_dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.file_upload_outlined, color: tokens.accent, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '导入 SillyTavern 聊天记录 (.jsonl)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    key: const Key('import_jsonl_pick_file_btn'),
                    onPressed: _importing ? null : _pickFile,
                    icon: const Icon(Icons.folder_open_rounded, size: 17),
                    label: const Text('选择 .jsonl / .json 文件'),
                  ),
                  Text(
                    _pickedFileName.isEmpty
                        ? '支持酒馆原版 .jsonl（含全部分支）'
                        : _pickedFileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('import_jsonl_text_field'),
                controller: _rawCtrl,
                minLines: 3,
                maxLines: 5,
                onChanged: (v) => _updateRaw(v),
                decoration: const InputDecoration(
                  labelText: '或直接粘贴 .jsonl / JSON 聊天内容',
                  hintText:
                      '{"user_name":"旅人","character_name":"..."}\n{"name":"...","is_user":false,"mes":"..."}',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              ),
              if (_preview != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('import_jsonl_preview_card'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withOpacityCompat(
                      tokens.isDark ? 0.14 : 0.10,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFF10B981).withOpacityCompat(0.35),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '已解析 ${_preview!.turnCount} 幕对话 | 共 ${_preview!.swipeCount} 个分支'
                        '${_preview!.characterName.isNotEmpty ? ' | 原角色：${_preview!.characterName}' : ''}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      if (_preview!.firstSnippet.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          '首幕：${_preview!.firstSnippet}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.8,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                      if (_preview!.lastSnippet.isNotEmpty &&
                          _preview!.turnCount > 1) ...[
                        const SizedBox(height: 2),
                        Text(
                          '末幕：${_preview!.lastSnippet}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.8,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (_errorMsg != null) ...[
                const SizedBox(height: 8),
                Text(
                  _errorMsg!,
                  style: TextStyle(
                    fontSize: 12.2,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                '导入方式',
                style: TextStyle(
                  fontSize: 12.8,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('新建世界线（推荐）',
                        style: TextStyle(fontSize: 12)),
                    selected: _selectedMode == 'new_worldline',
                    onSelected: (_) =>
                        setState(() => _selectedMode = 'new_worldline'),
                  ),
                  ChoiceChip(
                    label:
                        const Text('追加到当前末尾', style: TextStyle(fontSize: 12)),
                    selected: _selectedMode == 'append',
                    onSelected: (_) =>
                        setState(() => _selectedMode = 'append'),
                  ),
                  ChoiceChip(
                    label: const Text('替换当前（自动备份）',
                        style: TextStyle(fontSize: 12)),
                    selected: _selectedMode == 'replace',
                    onSelected: (_) =>
                        setState(() => _selectedMode = 'replace'),
                  ),
                ],
              ),
              if (_selectedMode == 'new_worldline') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _nameCtrl,
                  maxLength: 40,
                  decoration: InputDecoration(
                    labelText: '新世界线名称（留空自动命名）',
                    hintText: '例如：SillyTavern 迁移存档 - ${widget.characterName}',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    counterText: '',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _importing ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const Key('import_jsonl_confirm_btn'),
          onPressed: (_importing || _preview == null) ? null : _confirmImport,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: Text(_importing ? '正在导入…' : '确认导入'),
        ),
      ],
    );
  }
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
