import 'dart:convert';
import 'dart:typed_data';

import '../../../core/platform/desktop_file_io.dart';
import '../domain/chat_message.dart';

enum NovelExportFormat {
  html('html', '精装轻小说电子书 (.html)', 'text/html; charset=utf-8'),
  markdown('md', 'Markdown 章节排版 (.md)', 'text/markdown; charset=utf-8'),
  txt('txt', '纯净 TXT 阅读版 (.txt)', 'text/plain; charset=utf-8');

  const NovelExportFormat(this.ext, this.label, this.mimeType);
  final String ext;
  final String label;
  final String mimeType;
}

/// 轻小说电子书导出引擎：支持清洗思维链与系统标签，一键生成 MD / TXT / 羊皮纸+暗夜双主题单文件 HTML 电子书。
class ChatNovelExporter {
  static final RegExp _thinkTagRx = RegExp(
    r'<details(?=\s|>)[^>]*>[\s\S]*?</details\s*>|'
    r'<([A-Za-z0-9_\u4e00-\u9fff~-]*(?:think|thinking|thought|cot|reasoning|planning|draft|tucao|dice|roll|calc|calculation|judge|variable|scratchpad|思考|推理|思维|检定|判定|骰子|计算|推演)[A-Za-z0-9_\u4e00-\u9fff~-]*)(?=\s|>)[^>]*>[\s\S]*?</\1\s*>',
    caseSensitive: false,
  );
  static final RegExp _statusTagRx = RegExp(
    r'<(?:status|状态栏|status_bar)[^>]*>[\s\S]*?</(?:status|状态栏|status_bar)>',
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
    }
    if (stripStatusTags) {
      out = out.replaceAll(_statusTagRx, '');
    }
    out = out.replaceAll(_choiceTagRx, '');
    out = out.replaceAll(_multiBlankRx, '\n\n').trim();
    return out;
  }

  static String buildMarkdown({
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    bool stripThoughts = true,
    bool stripStatusTags = true,
  }) {
    final buf = StringBuffer();
    buf.writeln('# $bookTitle');
    buf.writeln();
    buf.writeln('> 墨屿酒馆 · 互动剧情典藏版');
    buf.writeln('> 旅伴：**$characterName** · 旅人：**$userName** · 共 ${messages.length} 幕');
    buf.writeln();
    buf.writeln('---');
    buf.writeln();

    var floor = 0;
    for (final msg in messages) {
      final text = cleanMessageText(
        msg.content,
        stripThoughts: stripThoughts,
        stripStatusTags: stripStatusTags,
      );
      if (text.isEmpty) continue;
      floor++;
      final speaker = msg.role == MessageRole.user ? userName : characterName;
      buf.writeln('### 第 $floor 幕 · $speaker');
      buf.writeln();
      buf.writeln(text);
      buf.writeln();
    }
    return buf.toString();
  }

  static String buildPlainText({
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    bool stripThoughts = true,
    bool stripStatusTags = true,
  }) {
    final buf = StringBuffer();
    buf.writeln('《$bookTitle》');
    buf.writeln('墨屿酒馆 · 互动剧情典藏 | 旅伴：$characterName | 旅人：$userName');
    buf.writeln('=' * 44);
    buf.writeln();

    var floor = 0;
    for (final msg in messages) {
      final text = cleanMessageText(
        msg.content,
        stripThoughts: stripThoughts,
        stripStatusTags: stripStatusTags,
      );
      if (text.isEmpty) continue;
      floor++;
      final speaker = msg.role == MessageRole.user ? userName : characterName;
      buf.writeln('【$floor · $speaker】');
      buf.writeln(text);
      buf.writeln();
      buf.writeln('-' * 28);
      buf.writeln();
    }
    return buf.toString();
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
    bool stripThoughts = true,
    bool stripStatusTags = true,
  }) {
    final bodyBuf = StringBuffer();
    var floor = 0;
    for (final msg in messages) {
      final text = cleanMessageText(
        msg.content,
        stripThoughts: stripThoughts,
        stripStatusTags: stripStatusTags,
      );
      if (text.isEmpty) continue;
      floor++;
      final isUser = msg.role == MessageRole.user;
      final speaker = isUser ? userName : characterName;
      bodyBuf.writeln('''
<article class="scene ${isUser ? 'scene-user' : 'scene-char'}">
  <header class="scene-head">
    <span class="speaker">${_escHtml(speaker)}</span>
    <span class="floor">#$floor</span>
  </header>
  <div class="scene-body">${_formatHtmlParagraphs(text)}</div>
</article>''');
    }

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
  }
  body.dark {
    --bg: #12101c; --card: #1b172a; --text: #ede7f6; --sub: #9f94b5;
    --accent: #ff8fb1; --dlg: #ff9ec2; --border: rgba(255,255,255,0.12);
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; padding: 36px 18px 80px; background: var(--bg); color: var(--text);
    font-family: "LXGW WenKai", "PingFang SC", "Microsoft YaHei", serif;
    line-height: 1.92; transition: background .25s, color .25s;
  }
  .wrap { max-width: 780px; margin: 0 auto; }
  .cover {
    background: var(--card); border: 1px solid var(--border); border-radius: 22px;
    padding: 30px 28px; margin-bottom: 26px; text-align: center;
    box-shadow: 0 12px 36px rgba(0,0,0,0.06);
  }
  .cover h1 { margin: 0 0 8px; font-size: 26px; letter-spacing: 0.04em; }
  .cover .meta { font-size: 13.5px; color: var(--sub); }
  .toolbar { margin-top: 16px; display: flex; justify-content: center; gap: 10px; }
  .btn {
    border: 1px solid var(--border); background: transparent; color: var(--text);
    padding: 6px 14px; border-radius: 999px; cursor: pointer; font-size: 13px;
  }
  .scene {
    background: var(--card); border: 1px solid var(--border); border-radius: 18px;
    padding: 20px 24px; margin-bottom: 16px;
  }
  .scene-user { border-left: 3px solid var(--accent); }
  .scene-head {
    display: flex; justify-content: space-between; align-items: center;
    margin-bottom: 10px; font-size: 13px;
  }
  .speaker { font-weight: 700; color: var(--accent); }
  .floor { color: var(--sub); font-size: 12px; }
  .scene-body p { margin: 0 0 11px; text-indent: 0; font-size: 16px; }
  .scene-body p:last-child { margin-bottom: 0; }
  .dlg { color: var(--dlg); font-weight: 600; }
</style>
</head>
<body>
<div class="wrap">
  <section class="cover">
    <h1>${_escHtml(bookTitle)}</h1>
    <div class="meta">墨屿酒馆 · 轻小说典藏版 · 旅伴：${_escHtml(characterName)} · 旅人：${_escHtml(userName)} · 共 $floor 幕</div>
    <div class="toolbar">
      <button class="btn" onclick="document.body.classList.toggle('dark')">切换 羊皮纸 / 深夜 护眼模式</button>
    </div>
  </section>
  ${bodyBuf.toString()}
</div>
</body>
</html>''';
  }

  static Future<String?> exportNovel({
    required NovelExportFormat format,
    required String bookTitle,
    required String characterName,
    required String userName,
    required List<ChatMessage> messages,
    bool stripThoughts = true,
    bool stripStatusTags = true,
  }) async {
    final content = switch (format) {
      NovelExportFormat.html => buildStyledHtml(
          bookTitle: bookTitle,
          characterName: characterName,
          userName: userName,
          messages: messages,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
        ),
      NovelExportFormat.markdown => buildMarkdown(
          bookTitle: bookTitle,
          characterName: characterName,
          userName: userName,
          messages: messages,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
        ),
      NovelExportFormat.txt => buildPlainText(
          bookTitle: bookTitle,
          characterName: characterName,
          userName: userName,
          messages: messages,
          stripThoughts: stripThoughts,
          stripStatusTags: stripStatusTags,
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
