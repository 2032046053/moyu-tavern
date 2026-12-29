import 'dart:convert';
import 'dart:typed_data';

import '../../../core/platform/desktop_file_io.dart';
import '../domain/chat_message.dart';
import '../domain/chat_studio_models.dart';

enum NovelExportFormat {
  html('html', '精装轻小说电子书 (.html)', 'text/html; charset=utf-8'),
  markdown('md', 'Markdown 章节排版 (.md)', 'text/markdown; charset=utf-8'),
  txt('txt', '纯净 TXT 阅读版 (.txt)', 'text/plain; charset=utf-8'),
  sillyTavernJsonl(
    'jsonl',
    'SillyTavern 聊天存档 (.jsonl)',
    'application/x-ndjson; charset=utf-8',
  );

  const NovelExportFormat(this.ext, this.label, this.mimeType);
  final String ext;
  final String label;
  final String mimeType;
}

/// 单个世界线分卷（支持多世界线合集导出与单线全量导出）
class NovelExportVolume {
  const NovelExportVolume({
    required this.id,
    required this.name,
    this.tag = '',
    this.isActive = false,
    required this.messages,
  });

  final String id;
  final String name;
  final String tag;
  final bool isActive;
  final List<ChatMessage> messages;
}

/// 从服务端 `/api/chats/{chatId}/export-full` 拉取的全量无截断剧情导出包
class ChatFullExportPayload {
  const ChatFullExportPayload({
    required this.characterName,
    required this.playerName,
    required this.activeWorldlineId,
    required this.selectedWorldlineId,
    required this.selectedWorldlineName,
    required this.totalMessages,
    required this.messages,
    this.volumes = const <NovelExportVolume>[],
    this.worldlines = const <WorldlineNodeModel>[],
  });

  final String characterName;
  final String playerName;
  final String activeWorldlineId;
  final String selectedWorldlineId;
  final String selectedWorldlineName;
  final int totalMessages;
  final List<ChatMessage> messages;
  final List<NovelExportVolume> volumes;
  final List<WorldlineNodeModel> worldlines;
}

class JsonlImportPreview {
  const JsonlImportPreview({
    required this.turnCount,
    required this.swipeCount,
    this.characterName = '',
    this.firstSnippet = '',
    this.lastSnippet = '',
  });

  final int turnCount;
  final int swipeCount;
  final String characterName;
  final String firstSnippet;
  final String lastSnippet;
}

/// 轻小说电子书导出引擎：支持云端全量无截断导出、多世界线分卷、群聊角色名识别、
/// 思维链与系统标签深度清洗，一键生成 MD / TXT / 羊皮纸+暗夜双主题单文件 HTML 电子书与 SillyTavern `.jsonl`。
class ChatNovelExporter {
  static final RegExp _thinkTagRx = RegExp(
    r'<details(?=\s|>)[^>]*>[\s\S]*?</details\s*>|'
    r'<textarea\b[^>]*(?:aria-hidden\s*=\s*["\x27]true["\x27]|stthink-source)[^>]*>[\s\S]*?</textarea\s*>|'
    r'<([A-Za-z0-9_\u4e00-\u9fff~-]*(?:think|thinking|thought|cot|reasoning|planning|draft|tucao|dice|roll|calc|calculation|judge|variable|scratchpad|思考|推理|思维|检定|判定|骰子|计算|推演)[A-Za-z0-9_\u4e00-\u9fff~-]*)(?=\s|>)[^>]*>[\s\S]*?</\1\s*>',
    caseSensitive: false,
  );
  static final RegExp _unclosedThinkTagRx = RegExp(
    r'<(?:think|thinking|thought|reasoning|cot|scratchpad|思考|推理)\b[^>]*>[\s\S]*$',
    caseSensitive: false,
  );
  static final RegExp _statusTagRx = RegExp(
    r'<(?:status|状态栏|status_bar|story_state|mvu_update|UpdateVariable|img_prompt)[^>]*>[\s\S]*?</(?:status|状态栏|status_bar|story_state|mvu_update|UpdateVariable|img_prompt)>',
    caseSensitive: false,
  );
  static final RegExp _choiceTagRx = RegExp(
    r'<(?:moyu_choices|options|choices|option_box|choice_box|next_options|next_actions|suggestions|quick_replies|选项|剧情选项|行动选项|分支选项|推荐选项|小此选项)[^>]*>[\s\S]*?</(?:moyu_choices|options|choices|option_box|choice_box|next_options|next_actions|suggestions|quick_replies|选项|剧情选项|行动选项|分支选项|推荐选项|小此选项)>',
    caseSensitive: false,
  );
  static final RegExp _multiBlankRx = RegExp(r'\n{3,}');

  static String cleanMessageText(
    String raw, {
    bool stripThoughts = true,
    bool stripStatusTags = true,
  }) {
    var out = raw.replaceAll('\r\n', '\n');
    if (stripThoughts) {
      out = out.replaceAll(_thinkTagRx, '');
      final beforeUnclosed = out.replaceAll(_unclosedThinkTagRx, '').trim();
      if (beforeUnclosed.isNotEmpty) {
        out = beforeUnclosed;
      }
    }
    if (stripStatusTags) {
      out = out.replaceAll(_statusTagRx, '');
    }
    out = out.replaceAll(_choiceTagRx, '');
    out = out.replaceAll(_multiBlankRx, '\n\n').trim();
    return out;
  }

  static String _resolveSpeaker(
    ChatMessage msg,
    String characterName,
    String userName,
  ) {
    if (msg.role == MessageRole.user) {
      return userName.trim().isEmpty ? '旅人' : userName.trim();
    }
    final customSpeaker = (msg.speakerName ?? '').trim();
    if (customSpeaker.isNotEmpty) return customSpeaker;
    return characterName.trim().isEmpty ? '角色' : characterName.trim();
  }

  static List<ChatMessage> sliceMessagesRange(
    List<ChatMessage> messages, {
    int? startFloor,
    int? endFloor,
  }) {
    if (messages.isEmpty) return const <ChatMessage>[];
    final startIdx =
        startFloor == null ? 0 : (startFloor - 1).clamp(0, messages.length - 1);
    final endIdx =
        endFloor == null ? messages.length : endFloor.clamp(startIdx + 1, messages.length);
    return messages.sublist(startIdx, endIdx);
  }

  static String _sceneMetaLabel(ChatMessage msg) {
    final st = msg.statusData;
    if (st == null) return '';
    final parts = <String>[];
    if (st.timeText.trim().isNotEmpty) parts.add(st.timeText.trim());
    if (st.location.trim().isNotEmpty) parts.add(st.location.trim());
    return parts.join(' · ');
  }

  static List<NovelExportVolume> _resolveVolumes({
    required List<ChatMessage> messages,
    List<NovelExportVolume>? volumes,
    int? startFloor,
    int? endFloor,
  }) {
    if (volumes != null && volumes.length > 1) {
      return volumes;
    }
    final sliced = sliceMessagesRange(
      messages,
      startFloor: startFloor,
      endFloor: endFloor,
    );
    return <NovelExportVolume>[
      NovelExportVolume(
        id: 'main',
        name: volumes != null && volumes.isNotEmpty ? volumes.first.name : '',
        messages: sliced,
      ),
    ];
  }

  static String buildMarkdown({
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    List<NovelExportVolume>? volumes,
    int? startFloor,
    int? endFloor,
    bool stripThoughts = true,
    bool stripStatusTags = true,
    bool includeSceneMeta = false,
  }) {
    final resolvedVols = _resolveVolumes(
      messages: messages,
      volumes: volumes,
      startFloor: startFloor,
      endFloor: endFloor,
    );
    final multiVolume = resolvedVols.length > 1;
    final bodyBuf = StringBuffer();
    var floor = 0;
    var totalChars = 0;

    for (var vIdx = 0; vIdx < resolvedVols.length; vIdx++) {
      final vol = resolvedVols[vIdx];
      if (multiVolume) {
        final volTag = vol.tag.trim().isNotEmpty ? '（${vol.tag.trim()}）' : '';
        bodyBuf.writeln('## 卷 ${vIdx + 1} · ${vol.name}$volTag');
        bodyBuf.writeln();
      }
      for (final msg in vol.messages) {
        final text = cleanMessageText(
          msg.content,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
        );
        if (text.isEmpty) continue;
        floor++;
        totalChars += text.length;
        final speaker = _resolveSpeaker(msg, characterName, userName);
        final meta = includeSceneMeta ? _sceneMetaLabel(msg) : '';
        bodyBuf.writeln(
          meta.isNotEmpty
              ? '### 第 $floor 幕 · $speaker（$meta）'
              : '### 第 $floor 幕 · $speaker',
        );
        bodyBuf.writeln();
        bodyBuf.writeln(text);
        bodyBuf.writeln();
      }
    }

    final header = StringBuffer()
      ..writeln('# $bookTitle')
      ..writeln()
      ..writeln('> 墨屿酒馆 · 互动剧情典藏版')
      ..writeln(
        '> 旅伴：**$characterName** · 旅人：**$userName** · 共 $floor 幕 · 约 $totalChars 字'
        '${multiVolume ? ' · 含 ${resolvedVols.length} 条世界线' : ''}',
      )
      ..writeln()
      ..writeln('---')
      ..writeln();

    return '$header$bodyBuf';
  }

  static String buildPlainText({
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    List<NovelExportVolume>? volumes,
    int? startFloor,
    int? endFloor,
    bool stripThoughts = true,
    bool stripStatusTags = true,
    bool includeSceneMeta = false,
  }) {
    final resolvedVols = _resolveVolumes(
      messages: messages,
      volumes: volumes,
      startFloor: startFloor,
      endFloor: endFloor,
    );
    final multiVolume = resolvedVols.length > 1;
    final bodyBuf = StringBuffer();
    var floor = 0;
    var totalChars = 0;

    for (var vIdx = 0; vIdx < resolvedVols.length; vIdx++) {
      final vol = resolvedVols[vIdx];
      if (multiVolume) {
        bodyBuf.writeln('════════ 卷 ${vIdx + 1}：${vol.name} ════════');
        bodyBuf.writeln();
      }
      for (final msg in vol.messages) {
        final text = cleanMessageText(
          msg.content,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
        );
        if (text.isEmpty) continue;
        floor++;
        totalChars += text.length;
        final speaker = _resolveSpeaker(msg, characterName, userName);
        final meta = includeSceneMeta ? _sceneMetaLabel(msg) : '';
        bodyBuf.writeln(
          meta.isNotEmpty ? '【$floor · $speaker | $meta】' : '【$floor · $speaker】',
        );
        bodyBuf.writeln(text);
        bodyBuf.writeln();
        bodyBuf.writeln('-' * 28);
        bodyBuf.writeln();
      }
    }

    final header = StringBuffer()
      ..writeln('《$bookTitle》')
      ..writeln(
        '墨屿酒馆 · 互动剧情典藏 | 旅伴：$characterName | 旅人：$userName | 共 $floor 幕 | 约 $totalChars 字',
      )
      ..writeln('=' * 44)
      ..writeln();

    return '$header$bodyBuf';
  }

  static String _escHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String _formatHtmlParagraphs(String text) {
    final lines = text.split('\n');
    final buf = StringBuffer();
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      var escaped = _escHtml(line);
      // 柔和突出中文引号台词
      escaped = escaped.replaceAllMapped(
        RegExp(r'([「『“][^」』”]+[」』”])'),
        (m) => '<span class="dlg">${m.group(1)}</span>',
      );
      buf.writeln('<p>$escaped</p>');
    }
    return buf.toString();
  }

  static String buildStyledHtml({
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    List<NovelExportVolume>? volumes,
    int? startFloor,
    int? endFloor,
    bool stripThoughts = true,
    bool stripStatusTags = true,
    bool includeSceneMeta = false,
  }) {
    final resolvedVols = _resolveVolumes(
      messages: messages,
      volumes: volumes,
      startFloor: startFloor,
      endFloor: endFloor,
    );
    final multiVolume = resolvedVols.length > 1;
    final bodyBuf = StringBuffer();
    final tocItems = <String>[];
    var floor = 0;
    var totalChars = 0;

    for (var vIdx = 0; vIdx < resolvedVols.length; vIdx++) {
      final vol = resolvedVols[vIdx];
      if (multiVolume) {
        final volId = 'vol-${vIdx + 1}';
        final volLabel = '卷 ${vIdx + 1} · ${vol.name}';
        tocItems.add('<a class="toc-vol" href="#$volId">${_escHtml(volLabel)}</a>');
        bodyBuf.writeln(
          '<h2 id="$volId" class="volume-banner">${_escHtml(volLabel)}</h2>',
        );
      }
      for (final msg in vol.messages) {
        final text = cleanMessageText(
          msg.content,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
        );
        if (text.isEmpty) continue;
        floor++;
        totalChars += text.length;
        final isUser = msg.role == MessageRole.user;
        final speaker = _resolveSpeaker(msg, characterName, userName);
        final meta = includeSceneMeta ? _sceneMetaLabel(msg) : '';
        if (floor == 1 || floor % 10 == 0) {
          final snippet = text.replaceAll(RegExp(r'\s+'), ' ');
          final shortPreview =
              snippet.length > 24 ? '${snippet.substring(0, 24)}…' : snippet;
          tocItems.add(
            '<a class="toc-item" href="#scene-$floor">#$floor ${_escHtml(speaker)}：${_escHtml(shortPreview)}</a>',
          );
        }
        final metaHtml = meta.isNotEmpty
            ? '<div class="scene-meta">${_escHtml(meta)}</div>'
            : '';
        bodyBuf.writeln('''
<article id="scene-$floor" class="scene ${isUser ? 'scene-user' : 'scene-char'}">
  <header class="scene-head">
    <span class="speaker">${_escHtml(speaker)}</span>
    <span class="floor">#$floor</span>
  </header>
  $metaHtml
  <div class="scene-body">${_formatHtmlParagraphs(text)}</div>
</article>''');
      }
    }

    final tocHtml = tocItems.length > 1
        ? '''
  <details class="toc-box">
    <summary>📑 快速目录跳转（共 $floor 幕 · 约 $totalChars 字）</summary>
    <nav class="toc-list">${tocItems.join('\n')}</nav>
  </details>'''
        : '';

    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>${_escHtml(bookTitle)} - 墨屿酒馆典藏电子书</title>
<style>
  :root {
    --bg: #f8f4ee; --card: #fffdf9; --text: #2e2436; --sub: #7a6b85;
    --accent: #fb7299; --dlg: #c22b64; --border: rgba(122,107,133,0.18);
    --font-size: 16px;
  }
  body.dark {
    --bg: #12101c; --card: #1b172a; --text: #ede7f6; --sub: #9f94b5;
    --accent: #ff8fb1; --dlg: #ff9ec2; --border: rgba(255,255,255,0.12);
  }
  * { box-sizing: border-box; }
  html { scroll-behavior: smooth; }
  body {
    margin: 0; padding: 36px 18px 80px; background: var(--bg); color: var(--text);
    font-family: "LXGW WenKai", "PingFang SC", "Microsoft YaHei", serif;
    line-height: 1.92; transition: background .25s, color .25s;
  }
  .wrap { max-width: 780px; margin: 0 auto; }
  .cover {
    background: var(--card); border: 1px solid var(--border); border-radius: 22px;
    padding: 30px 28px; margin-bottom: 22px; text-align: center;
    box-shadow: 0 12px 36px rgba(0,0,0,0.06);
  }
  .cover h1 { margin: 0 0 8px; font-size: 26px; letter-spacing: 0.04em; }
  .cover .meta { font-size: 13.5px; color: var(--sub); }
  .toolbar { margin-top: 16px; display: flex; flex-wrap: wrap; justify-content: center; gap: 10px; }
  .btn {
    border: 1px solid var(--border); background: transparent; color: var(--text);
    padding: 6px 14px; border-radius: 999px; cursor: pointer; font-size: 13px;
  }
  .toc-box {
    background: var(--card); border: 1px solid var(--border); border-radius: 16px;
    padding: 12px 18px; margin-bottom: 20px;
  }
  .toc-box summary { cursor: pointer; font-weight: 700; font-size: 14px; color: var(--accent); }
  .toc-list {
    margin-top: 10px; display: grid; grid-template-columns: repeat(auto-fill, minmax(230px, 1fr));
    gap: 6px 12px; max-height: 280px; overflow-y: auto;
  }
  .toc-vol {
    grid-column: 1 / -1; margin-top: 8px; font-weight: 700; color: var(--accent);
    text-decoration: none; font-size: 13.5px;
  }
  .toc-item {
    color: var(--sub); text-decoration: none; font-size: 12.5px;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  .toc-item:hover { color: var(--accent); }
  .volume-banner {
    margin: 28px 0 14px; padding: 10px 18px; border-radius: 14px;
    background: var(--card); border-left: 4px solid var(--accent);
    font-size: 17px; color: var(--text);
  }
  .scene {
    background: var(--card); border: 1px solid var(--border); border-radius: 18px;
    padding: 20px 24px; margin-bottom: 16px;
  }
  .scene-user { border-left: 3px solid var(--accent); }
  .scene-head {
    display: flex; justify-content: space-between; align-items: center;
    margin-bottom: 6px; font-size: 13px;
  }
  .scene-meta { font-size: 12px; color: var(--sub); margin-bottom: 10px; }
  .speaker { font-weight: 700; color: var(--accent); }
  .floor { color: var(--sub); font-size: 12px; }
  .scene-body p { margin: 0 0 11px; text-indent: 0; font-size: var(--font-size); }
  .scene-body p:last-child { margin-bottom: 0; }
  .dlg { color: var(--dlg); font-weight: 600; }
</style>
</head>
<body>
<div class="wrap">
  <section class="cover">
    <h1>${_escHtml(bookTitle)}</h1>
    <div class="meta">墨屿酒馆 · 轻小说典藏版 · 旅伴：${_escHtml(characterName)} · 旅人：${_escHtml(userName)} · 共 $floor 幕 · 约 $totalChars 字</div>
    <div class="toolbar">
      <button class="btn" onclick="document.body.classList.toggle('dark')">切换 羊皮纸 / 深夜 模式</button>
      <button class="btn" onclick="adjustSize(-1)">A- 缩小字号</button>
      <button class="btn" onclick="adjustSize(1)">A+ 增大字号</button>
    </div>
  </section>
  $tocHtml
  ${bodyBuf.toString()}
</div>
<script>
  let curSize = 16;
  function adjustSize(d) {
    curSize = Math.max(13, Math.min(24, curSize + d));
    document.documentElement.style.setProperty('--font-size', curSize + 'px');
  }
</script>
</body>
</html>''';
  }

  static String buildSillyTavernJsonl({
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    int? startFloor,
    int? endFloor,
  }) {
    final targetMsgs = sliceMessagesRange(
      messages,
      startFloor: startFloor,
      endFloor: endFloor,
    );
    final now = DateTime.now().toUtc();
    final headerDate =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}@${now.hour.toString().padLeft(2, '0')}h${now.minute.toString().padLeft(2, '0')}m${now.second.toString().padLeft(2, '0')}s';
    final lines = <String>[
      jsonEncode(<String, dynamic>{
        'user_name': userName.isEmpty ? '旅人' : userName,
        'character_name': characterName.isEmpty ? '角色' : characterName,
        'create_date': headerDate,
        'chat_metadata': <String, dynamic>{
          'moyu_tavern_export': true,
          'exported_at': now.toIso8601String(),
          'exported_turns': targetMsgs.length,
        },
      }),
    ];
    for (final msg in targetMsgs) {
      final isUser = msg.role == MessageRole.user;
      final swipes = msg.branches.isEmpty ? <String>[msg.content] : msg.branches;
      final swipeId = msg.activeBranchIndex.clamp(0, swipes.length - 1);
      final speaker = _resolveSpeaker(msg, characterName, userName);
      final row = <String, dynamic>{
        'name': speaker,
        'is_user': isUser,
        'is_system': false,
        'send_date': msg.createdAt.toUtc().toIso8601String(),
        'mes': swipes[swipeId],
        'extra': <String, dynamic>{},
      };
      if (!isUser || swipes.length > 1) {
        row['swipes'] = swipes;
        row['swipe_id'] = swipeId;
      }
      lines.add(jsonEncode(row));
    }
    return '${lines.join('\n')}\n';
  }

  /// 纯本地极速预检 SillyTavern `.jsonl` / JSON 聊天记录条数与多分支数（零网络开销）
  static JsonlImportPreview? previewJsonlStats(String raw) {
    final trimmed = raw.replaceFirst('\ufeff', '').trim();
    if (trimmed.isEmpty) return null;
    final records = <Map<String, dynamic>>[];

    dynamic whole;
    if (trimmed.startsWith('[') ||
        (trimmed.startsWith('{') && !trimmed.contains('\n'))) {
      try {
        whole = jsonDecode(trimmed);
      } catch (_) {}
    } else if (trimmed.startsWith('{')) {
      final firstLine = trimmed.split('\n').first.trim();
      try {
        jsonDecode(firstLine);
      } catch (_) {
        try {
          whole = jsonDecode(trimmed);
        } catch (_) {}
      }
    }

    if (whole is List) {
      for (final item in whole) {
        if (item is Map) records.add(Map<String, dynamic>.from(item));
      }
    } else if (whole is Map) {
      final m = Map<String, dynamic>.from(whole);
      if (m['messages'] is List) {
        for (final item in (m['messages'] as List)) {
          if (item is Map) records.add(Map<String, dynamic>.from(item));
        }
      } else if (m['chat'] is List) {
        for (final item in (m['chat'] as List)) {
          if (item is Map) records.add(Map<String, dynamic>.from(item));
        }
      } else {
        records.add(m);
      }
    } else {
      for (final rawLine in trimmed.split('\n')) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        try {
          final obj = jsonDecode(line);
          if (obj is Map) records.add(Map<String, dynamic>.from(obj));
        } catch (_) {}
      }
    }

    var turns = 0;
    var swipes = 0;
    var charName = '';
    var firstSnippet = '';
    var lastSnippet = '';

    for (final rec in records) {
      final hasMes = rec.containsKey('mes') ||
          rec.containsKey('content') ||
          rec.containsKey('swipes') ||
          rec.containsKey('branches');
      if (!hasMes &&
          (rec.containsKey('character_name') ||
              rec.containsKey('user_name') ||
              rec.containsKey('chat_metadata'))) {
        if (charName.isEmpty && rec['character_name'] != null) {
          charName = rec['character_name'].toString().trim();
        }
        continue;
      }
      if (rec['is_system'] == true) continue;
      final rawRole = (rec['role'] ?? '').toString().toLowerCase();
      if (rawRole == 'system') continue;

      final mes = (rec['mes'] ?? rec['content'] ?? '').toString();
      final sw = rec['swipes'] is List
          ? (rec['swipes'] as List)
          : (rec['branches'] is List ? (rec['branches'] as List) : null);
      final branchCount = (sw != null && sw.isNotEmpty) ? sw.length : 1;
      final previewText = (mes.isNotEmpty
              ? mes
              : (sw != null && sw.isNotEmpty ? sw.first.toString() : ''))
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (previewText.isEmpty) continue;

      turns++;
      swipes += branchCount;
      if (firstSnippet.isEmpty) {
        firstSnippet = previewText.length > 60
            ? '${previewText.substring(0, 60)}…'
            : previewText;
      }
      lastSnippet = previewText.length > 60
          ? '${previewText.substring(0, 60)}…'
          : previewText;
    }

    if (turns == 0) return null;
    return JsonlImportPreview(
      turnCount: turns,
      swipeCount: swipes,
      characterName: charName,
      firstSnippet: firstSnippet,
      lastSnippet: lastSnippet,
    );
  }

  static Future<String?> exportNovel({
    required NovelExportFormat format,
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    List<NovelExportVolume>? volumes,
    int? startFloor,
    int? endFloor,
    bool stripThoughts = true,
    bool stripStatusTags = true,
    bool includeSceneMeta = false,
  }) async {
    final content = switch (format) {
      NovelExportFormat.html => buildStyledHtml(
          bookTitle: bookTitle,
          characterName: characterName,
          userName: userName,
          messages: messages,
          volumes: volumes,
          startFloor: startFloor,
          endFloor: endFloor,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
          includeSceneMeta: includeSceneMeta,
        ),
      NovelExportFormat.markdown => buildMarkdown(
          bookTitle: bookTitle,
          characterName: characterName,
          userName: userName,
          messages: messages,
          volumes: volumes,
          startFloor: startFloor,
          endFloor: endFloor,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
          includeSceneMeta: includeSceneMeta,
        ),
      NovelExportFormat.txt => buildPlainText(
          bookTitle: bookTitle,
          characterName: characterName,
          userName: userName,
          messages: messages,
          volumes: volumes,
          startFloor: startFloor,
          endFloor: endFloor,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
          includeSceneMeta: includeSceneMeta,
        ),
      NovelExportFormat.sillyTavernJsonl => buildSillyTavernJsonl(
          characterName: characterName,
          userName: userName,
          messages: messages,
          startFloor: startFloor,
          endFloor: endFloor,
        ),
    };
    final safe = bookTitle.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    final fileName = '${safe.isEmpty ? "moyu_story" : safe}.${format.ext}';
    final bytes = Uint8List.fromList(utf8.encode(content));
    return saveBytesAsFile(
      bytes: bytes,
      fileName: fileName,
      mimeType: format.mimeType,
      dialogTitle: '导出轻小说剧情记录',
    );
  }
}
