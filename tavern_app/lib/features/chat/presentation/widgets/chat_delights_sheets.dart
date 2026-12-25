import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/audio/ambient_sound_service.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/platform/poster_image_saver.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../domain/chat_message.dart';
import '../../domain/chat_novel_exporter.dart';
import 'preset_choice_card.dart';

// ═══════════════════════════════════════════════════════════════════
// 1. 油腻套话雷达 + 会话避雷词持久化（Anti-Cliché Radar）
// ═══════════════════════════════════════════════════════════════════

@immutable
class ClicheHit {
  const ClicheHit({
    required this.phrase,
    required this.count,
    required this.isBuiltin,
  });

  final String phrase;
  final int count;
  final bool isBuiltin;
}

class SessionBannedPhrasesStore {
  static String _key(String characterId) => 'moyu_banned_phrases_v1_$characterId';

  static Future<List<String>> load(String characterId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(characterId));
      if (raw == null || raw.isEmpty) return const <String>[];
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList();
      }
    } catch (_) {}
    return const <String>[];
  }

  static Future<void> save(String characterId, List<String> phrases) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final clean = phrases
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .take(24)
          .toList();
      await prefs.setString(_key(characterId), jsonEncode(clean));
    } catch (_) {}
  }
}

/// 纯本地零 Token 油腻词/高频复读扫描器
class ClicheRadarAnalyzer {
  static const List<String> builtinCliches = <String>[
    '嘴角勾起',
    '不易察觉的弧度',
    '空气仿佛凝固',
    '眼中闪过一丝',
    '一丝复杂',
    '喉结上下滚动',
    '指节微微发白',
    '微微一怔',
    '低沉而富有磁性',
    '泛起一抹红晕',
    '呼吸微微一滞',
    '意味深长',
    '不由自主地',
    '心头一紧',
    '声音有些沙哑',
    '瞳孔骤缩',
    '若有所思',
    '轻轻叹了口气',
    '带着几分',
    '令人窒息',
    '仿佛时间静止',
    '嘴角微微上扬',
    '眼底掠过',
    '目光深邃',
    '指尖微微颤抖',
    '一时间竟',
    '声音低沉',
    '微不可察',
    '心跳漏了一拍',
    '说不清道不明',
    '唇角轻扬',
    '深吸了一口气',
  ];

  static final RegExp _zhRunRe = RegExp(r'[\u4e00-\u9fff]{4,10}');
  static final Map<String, List<ClicheHit>> _memoCache =
      <String, List<ClicheHit>>{};

  /// 扫描近 20 条角色回复，返回命中高频油腻词与重复短句列表（按频次降序，内置轻量缓存消除流式重建卡顿）
  static List<ClicheHit> analyze(List<ChatMessage> messages) {
    final assistantReplies = messages
        .where((m) => m.role == MessageRole.assistant && !m.isStreaming)
        .toList();
    final recent = assistantReplies.length > 20
        ? assistantReplies.sublist(assistantReplies.length - 20)
        : assistantReplies;
    if (recent.isEmpty) return const <ClicheHit>[];

    final sigBuf = StringBuffer()..write(recent.length);
    for (final m in recent) {
      sigBuf
        ..write('|')
        ..write(m.id)
        ..write(':')
        ..write(m.activeBranchIndex)
        ..write(':')
        ..write(m.content.length)
        ..write(':')
        ..write(m.content.hashCode);
    }
    final cacheKey = sigBuf.toString();
    final cached = _memoCache[cacheKey];
    if (cached != null) return cached;

    final cleanedTexts = recent
        .map(
          (m) => ChatNovelExporter.cleanMessageText(
            m.content,
            stripThoughts: true,
            stripStatusTags: true,
          ),
        )
        .where((t) => t.isNotEmpty)
        .toList();
    if (cleanedTexts.isEmpty) return const <ClicheHit>[];

    final hits = <String, ClicheHit>{};

    // 1) 内置高频油腻套话库扫描
    for (final phrase in builtinCliches) {
      var total = 0;
      for (final text in cleanedTexts) {
        var idx = 0;
        while (true) {
          final found = text.indexOf(phrase, idx);
          if (found < 0) break;
          total++;
          idx = found + phrase.length;
        }
      }
      if (total >= 2) {
        hits[phrase] = ClicheHit(phrase: phrase, count: total, isBuiltin: true);
      }
    }

    // 2) 自动发现近期高频重复 4~6 字片段（跨回复重复 >= 3 次）
    final ngramDocs = <String, int>{};
    for (final text in cleanedTexts) {
      final seenInMsg = <String>{};
      for (final m in _zhRunRe.allMatches(text)) {
        final seg = m.group(0)!;
        if (seg.length <= 6) {
          seenInMsg.add(seg);
        } else {
          for (var i = 0; i <= seg.length - 5 && i < 16; i += 2) {
            seenInMsg.add(seg.substring(i, i + 5));
          }
        }
      }
      for (final gram in seenInMsg) {
        ngramDocs[gram] = (ngramDocs[gram] ?? 0) + 1;
      }
    }

    final sortedAuto = ngramDocs.entries
        .where((e) => e.value >= 3 && !hits.containsKey(e.key))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    for (final entry in sortedAuto) {
      final subsumed = hits.keys.any(
        (existing) =>
            existing.contains(entry.key) || entry.key.contains(existing),
      );
      if (subsumed) continue;
      hits[entry.key] = ClicheHit(
        phrase: entry.key,
        count: entry.value,
        isBuiltin: false,
      );
      if (hits.length >= 18) break;
    }

    final result = List<ClicheHit>.unmodifiable(
      hits.values.toList()
        ..sort((a, b) {
          final byCount = b.count.compareTo(a.count);
          if (byCount != 0) return byCount;
          return a.isBuiltin == b.isBuiltin ? 0 : (a.isBuiltin ? -1 : 1);
        }),
    );
    if (_memoCache.length >= 12) {
      _memoCache.remove(_memoCache.keys.first);
    }
    _memoCache[cacheKey] = result;
    return result;
  }
}

/// 弹出「油腻套话雷达 + 会话禁词清单」弹窗
Future<void> showClicheRadarSheet(
  BuildContext context, {
  required String characterName,
  required Color accentColor,
  required List<ChatMessage> messages,
  required List<String> activeBannedPhrases,
  required ValueChanged<List<String>> onUpdateBannedPhrases,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ClicheRadarSheet(
      characterName: characterName,
      accentColor: accentColor,
      messages: messages,
      initialBanned: activeBannedPhrases,
      onChanged: onUpdateBannedPhrases,
    ),
  );
}

class _ClicheRadarSheet extends StatefulWidget {
  const _ClicheRadarSheet({
    required this.characterName,
    required this.accentColor,
    required this.messages,
    required this.initialBanned,
    required this.onChanged,
  });

  final String characterName;
  final Color accentColor;
  final List<ChatMessage> messages;
  final List<String> initialBanned;
  final ValueChanged<List<String>> onChanged;

  @override
  State<_ClicheRadarSheet> createState() => _ClicheRadarSheetState();
}

class _ClicheRadarSheetState extends State<_ClicheRadarSheet> {
  late final List<ClicheHit> _hits;
  late final Set<String> _banned;
  final TextEditingController _customCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _hits = ClicheRadarAnalyzer.analyze(widget.messages);
    _banned = Set<String>.from(widget.initialBanned);
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    super.dispose();
  }

  void _togglePhrase(String phrase) {
    final clean = phrase.trim();
    if (clean.isEmpty) return;
    setState(() {
      if (!_banned.remove(clean)) {
        if (_banned.length < 24) {
          _banned.add(clean);
        }
      }
    });
    widget.onChanged(_banned.toList());
  }

  void _addCustom() {
    final text = _customCtrl.text.trim();
    if (text.isEmpty) return;
    _customCtrl.clear();
    if (!_banned.contains(text) && _banned.length < 24) {
      setState(() => _banned.add(text));
      widget.onChanged(_banned.toList());
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 560,
              maxHeight: MediaQuery.sizeOf(context).height * 0.84,
            ),
            child: Container(
              key: const Key('cliche_radar_sheet'),
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.97),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: widget.accentColor.withValues(alpha: 0.38),
                ),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.cleaning_services_rounded,
                          color: widget.accentColor,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '防复读油腻词雷达 · ${widget.characterName}',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '纯本地统计近 20 轮高频套话，点一下即可加入本局避雷词（发送时自动作为文风负向约束注入，不占正文）。',
                      style: TextStyle(
                        fontSize: 12.2,
                        height: 1.45,
                        color: tokens.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('cliche_custom_input'),
                            controller: _customCtrl,
                            onSubmitted: (_) => _addCustom(),
                            style: TextStyle(
                              fontSize: 13.5,
                              color: tokens.primaryText,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '手动添加不想看到的口癖或套话…',
                              hintStyle: TextStyle(
                                fontSize: 12.8,
                                color: tokens.secondaryText,
                              ),
                              filled: true,
                              fillColor: tokens.primaryText.withValues(alpha: 0.05),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                                borderSide: BorderSide(color: tokens.glassBorder),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                                borderSide: BorderSide(color: tokens.glassBorder),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          key: const Key('cliche_add_custom_btn'),
                          onPressed: _addCustom,
                          child: const Text('加禁词'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '📡 近期高频复读预警（${_hits.length} 项）',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_hits.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: tokens.primaryText.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Text(
                          '当前近期回复文风很清爽，未检出明显复读套话！你也可以在下方直接勾选常见油腻词提前预防。',
                          style: TextStyle(
                            fontSize: 12.4,
                            color: tokens.secondaryText,
                          ),
                        ),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _hits.map((hit) {
                          final active = _banned.contains(hit.phrase);
                          final hot = hit.count >= 4;
                          final badgeColor = active
                              ? widget.accentColor
                              : (hot
                                  ? const Color(0xFFEF4444)
                                  : const Color(0xFFF59E0B));
                          return FilterChip(
                            selected: active,
                            onSelected: (_) => _togglePhrase(hit.phrase),
                            selectedColor:
                                widget.accentColor.withValues(alpha: 0.22),
                            checkmarkColor: widget.accentColor,
                            label: Text(
                              '${hit.phrase} ×${hit.count}',
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w600,
                                color: active ? widget.accentColor : badgeColor,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Text(
                          '🛡️ 本局已启用避雷词（${_banned.length}/24）',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        const Spacer(),
                        if (_banned.isNotEmpty)
                          TextButton(
                            onPressed: () {
                              setState(() => _banned.clear());
                              widget.onChanged(const <String>[]);
                            },
                            child: const Text('一键清空'),
                          ),
                      ],
                    ),
                    if (_banned.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: _banned.map((p) {
                          return InputChip(
                            label: Text(
                              p,
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.primaryText,
                              ),
                            ),
                            onDeleted: () => _togglePhrase(p),
                            deleteIconColor: tokens.secondaryText,
                            backgroundColor:
                                widget.accentColor.withValues(alpha: 0.14),
                          );
                        }).toList(),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      '常见油腻套话快捷屏蔽',
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
                        color: tokens.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: ClicheRadarAnalyzer.builtinCliches
                          .take(10)
                          .map((phrase) {
                        final active = _banned.contains(phrase);
                        return ActionChip(
                          label: Text(
                            active ? '✓ $phrase' : '+ $phrase',
                            style: TextStyle(
                              fontSize: 11.6,
                              color: active
                                  ? widget.accentColor
                                  : tokens.secondaryText,
                            ),
                          ),
                          onPressed: () => _togglePhrase(phrase),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 2. 卡壳救星 · 一键微剧情钩子（Plot Spark）
// ═══════════════════════════════════════════════════════════════════

@immutable
class PlotSparkItem {
  const PlotSparkItem({
    required this.emoji,
    required this.tag,
    required this.title,
    required this.promptText,
  });

  final String emoji;
  final String tag;
  final String title;
  final String promptText;

  factory PlotSparkItem.fromJson(Map<String, dynamic> json) {
    return PlotSparkItem(
      emoji: (json['emoji'] ?? '⚡').toString(),
      tag: (json['tag'] ?? '微剧情').toString(),
      title: (json['title'] ?? '突发小插曲').toString(),
      promptText: (json['promptText'] ?? '').toString(),
    );
  }
}

Future<void> showPlotSparkSheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  required Color accentColor,
  required String recentContext,
  required ValueChanged<String> onFillInput,
  required ValueChanged<String> onSendDirectly,
  ValueChanged<String>? onUseAsWhisper,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _PlotSparkSheet(
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      recentContext: recentContext,
      onFillInput: onFillInput,
      onSendDirectly: onSendDirectly,
      onUseAsWhisper: onUseAsWhisper,
    ),
  );
}

class _PlotSparkSheet extends StatefulWidget {
  const _PlotSparkSheet({
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    required this.recentContext,
    required this.onFillInput,
    required this.onSendDirectly,
    this.onUseAsWhisper,
  });

  final String characterId;
  final String characterName;
  final Color accentColor;
  final String recentContext;
  final ValueChanged<String> onFillInput;
  final ValueChanged<String> onSendDirectly;
  final ValueChanged<String>? onUseAsWhisper;

  @override
  State<_PlotSparkSheet> createState() => _PlotSparkSheetState();
}

class _PlotSparkSheetState extends State<_PlotSparkSheet> {
  bool _loading = false;
  List<PlotSparkItem> _items = const <PlotSparkItem>[];

  List<PlotSparkItem> _fallbackSparks() {
    final name = widget.characterName;
    return <PlotSparkItem>[
      PlotSparkItem(
        emoji: '📱',
        tag: '突生变故',
        title: '桌边手机突然亮起一条陌生备注消息',
        promptText:
            '*放在桌边的手机忽然震动亮起，屏幕上跳出一条备注神秘的未读消息，我下意识瞥了$name一眼* 「……这是谁发来的？」',
      ),
      PlotSparkItem(
        emoji: '🌧️',
        tag: '心动升温',
        title: '窗外骤雨停电，屋内只剩微弱余光',
        promptText:
            '*窗外忽地响起急促雨声，头顶灯光闪烁两下后彻底熄灭，昏暗里我和$name的距离骤然拉近* 「别动，我先扶着你，别撞到桌角。」',
      ),
      PlotSparkItem(
        emoji: '🗝️',
        tag: '反转伏笔',
        title: '书页间滑出一张写着名字的旧纸条',
        promptText:
            '*我不经意碰落桌角的一本书，夹层里滑出一张字迹泛黄的旧纸条，上面竟然写着$name的名字* 「这个……你早就藏在这里了吗？」',
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    _items = _fallbackSparks();
    if (TavernApiClient.instance.hasToken) {
      unawaited(_fetchRemote());
    }
  }

  Future<void> _fetchRemote() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/play/plot-sparks',
        {
          'characterId': widget.characterId,
          'recentContext': widget.recentContext,
        },
      );
      final raw = res['sparks'];
      if (raw is List && raw.isNotEmpty) {
        final parsed = raw
            .whereType<Map>()
            .map((e) => PlotSparkItem.fromJson(Map<String, dynamic>.from(e)))
            .where((e) => e.promptText.trim().isNotEmpty)
            .toList();
        if (parsed.isNotEmpty && mounted) {
          setState(() => _items = parsed);
        }
      }
    } catch (_) {
      // 离线或接口异常时无感保留本地高代入感钩子
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(context).height * 0.82,
          ),
          child: Container(
            key: const Key('plot_spark_sheet'),
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: 0.97),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: widget.accentColor.withValues(alpha: 0.38),
              ),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.bolt_rounded,
                        color: widget.accentColor,
                        size: 21,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '卡壳救星 · 一键微剧情钩子',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      if (_loading)
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: widget.accentColor,
                          ),
                        )
                      else
                        TextButton.icon(
                          onPressed: _fetchRemote,
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('换一组'),
                        ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(
                          Icons.close_rounded,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    '聊到词穷时丢进一个小插曲，立刻激活新戏剧张力；也可以一键塞进「导演秘密纸条」让 AI 悄悄触发。',
                    style: TextStyle(
                      fontSize: 12.2,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final spark in _items)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.primaryText.withValues(alpha: 0.045),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: widget.accentColor.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '${spark.emoji} ${spark.tag}',
                                style: TextStyle(
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w800,
                                  color: widget.accentColor,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  spark.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.2,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            spark.promptText,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            alignment: WrapAlignment.end,
                            children: [
                              if (widget.onUseAsWhisper != null)
                                OutlinedButton(
                                  onPressed: () {
                                    Navigator.of(context).pop();
                                    widget.onUseAsWhisper!(spark.title);
                                  },
                                  child: const Text('塞进秘密纸条'),
                                ),
                              TextButton(
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onFillInput(spark.promptText);
                                },
                                child: const Text('填入输入框'),
                              ),
                              FilledButton.tonal(
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onSendDirectly(spark.promptText);
                                },
                                child: const Text('直接抛出'),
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
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 3. 名场面金句卡片一键生图分享（Quote Poster Card + PNG Export）
// ═══════════════════════════════════════════════════════════════════

enum _PosterThemeStyle {
  starlightGlass,
  sakuraLetter,
  cinemaGold,
  vintageFilm,
}

Future<void> showQuotePosterSheet(
  BuildContext context, {
  required String characterName,
  required String characterTitle,
  required String quoteText,
  required Color accentColor,
  String? portraitUrl,
  CharacterStatusData? status,
  VoidCallback? onAlsoSavePolaroid,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _QuotePosterSheet(
      characterName: characterName,
      characterTitle: characterTitle,
      quoteText: PresetChoiceParser.stripChoiceBlocks(quoteText),
      accentColor: accentColor,
      portraitUrl: portraitUrl,
      status: status,
      onAlsoSavePolaroid: onAlsoSavePolaroid,
    ),
  );
}

class _QuotePosterSheet extends StatefulWidget {
  const _QuotePosterSheet({
    required this.characterName,
    required this.characterTitle,
    required this.quoteText,
    required this.accentColor,
    this.portraitUrl,
    this.status,
    this.onAlsoSavePolaroid,
  });

  final String characterName;
  final String characterTitle;
  final String quoteText;
  final Color accentColor;
  final String? portraitUrl;
  final CharacterStatusData? status;
  final VoidCallback? onAlsoSavePolaroid;

  @override
  State<_QuotePosterSheet> createState() => _QuotePosterSheetState();
}

class _QuotePosterSheetState extends State<_QuotePosterSheet> {
  final GlobalKey _posterKey = GlobalKey();
  late final TextEditingController _quoteCtrl;
  _PosterThemeStyle _style = _PosterThemeStyle.starlightGlass;
  bool _showStamp = true;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    final cleaned = ChatNovelExporter.cleanMessageText(
      widget.quoteText,
      stripThoughts: true,
      stripStatusTags: true,
    ).trim();
    final trimmed =
        cleaned.length > 260 ? '${cleaned.substring(0, 258)}…' : cleaned;
    _quoteCtrl = TextEditingController(text: trimmed);
  }

  @override
  void dispose() {
    _quoteCtrl.dispose();
    super.dispose();
  }

  Future<void> _exportPng() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final boundary =
          _posterKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        throw StateError('海报画布尚未准备就绪');
      }
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) {
        throw StateError('无法编码 PNG 字节');
      }
      final bytes = byteData.buffer.asUint8List();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final saved = await savePosterPngBytes(
        bytes: bytes,
        suggestedFileName: 'moyu_quote_${widget.characterName}_$ts.png',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved == null
                ? '已取消保存海报'
                : '🖼️ 名场面金句卡片已保存：$saved',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出海报失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    final (bgColors, fgColor, subColor, borderColor) = switch (_style) {
      _PosterThemeStyle.starlightGlass => (
          <Color>[
            const Color(0xFF14112A),
            Color.lerp(const Color(0xFF231842), widget.accentColor, 0.28)!,
            const Color(0xFF0E1325),
          ],
          const Color(0xFFF8F7FF),
          const Color(0xFFC8C2E8),
          widget.accentColor.withValues(alpha: 0.65),
        ),
      _PosterThemeStyle.sakuraLetter => (
          const <Color>[
            Color(0xFFFFF8FA),
            Color(0xFFFFEDF3),
            Color(0xFFFDF5E9),
          ],
          const Color(0xFF33222B),
          const Color(0xFF8C6373),
          const Color(0xFFF09DB8),
        ),
      _PosterThemeStyle.cinemaGold => (
          const <Color>[
            Color(0xFF191512),
            Color(0xFF2A2118),
            Color(0xFF120F0D),
          ],
          const Color(0xFFF7E9CC),
          const Color(0xFFD1B37F),
          const Color(0xFFE0B86A),
        ),
      _PosterThemeStyle.vintageFilm => (
          const <Color>[
            Color(0xFF1C2329),
            Color(0xFF24313A),
            Color(0xFF141A1F),
          ],
          const Color(0xFFEFF4F7),
          const Color(0xFFA7BCC7),
          const Color(0xFF7FA6BA),
        ),
    };

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 540,
              maxHeight: MediaQuery.sizeOf(context).height * 0.90,
            ),
            child: Container(
              key: const Key('quote_poster_sheet'),
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.97),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: widget.accentColor.withValues(alpha: 0.4),
                ),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_mosaic_rounded,
                          color: widget.accentColor,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '名场面金句卡片 · 一键生图分享',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // 风格切换
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final entry in const [
                          (_PosterThemeStyle.starlightGlass, '🌌 琉璃夜幕'),
                          (_PosterThemeStyle.sakuraLetter, '🌸 樱落信笺'),
                          (_PosterThemeStyle.cinemaGold, '✨ 鎏金剧照'),
                          (_PosterThemeStyle.vintageFilm, '🎞️ 复古胶片'),
                        ])
                          ChoiceChip(
                            label: Text(entry.$2),
                            selected: _style == entry.$1,
                            onSelected: (_) => setState(() => _style = entry.$1),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // 可截图的 RepaintBoundary 高定海报预览
                    RepaintBoundary(
                      key: _posterKey,
                      child: Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: bgColors,
                          ),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(color: borderColor, width: 1.4),
                          boxShadow: [
                            BoxShadow(
                              color: widget.accentColor.withValues(alpha: 0.18),
                              blurRadius: 20,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if ((widget.portraitUrl ?? '').trim().isNotEmpty)
                                  ClipOval(
                                    child: SizedBox(
                                      width: 46,
                                      height: 46,
                                      child: TavernPortraitImage(
                                        source: widget.portraitUrl!,
                                        enableVideo: false,
                                        enableAnimation: false,
                                        maxDecodeWidth: 160,
                                      ),
                                    ),
                                  )
                                else
                                  CircleAvatar(
                                    radius: 22,
                                    backgroundColor:
                                        widget.accentColor.withValues(alpha: 0.25),
                                    child: Text(
                                      widget.characterName.isNotEmpty
                                          ? widget.characterName.substring(0, 1)
                                          : '墨',
                                      style: TextStyle(
                                        color: fgColor,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.characterName,
                                        style: TextStyle(
                                          fontSize: 16.5,
                                          fontWeight: FontWeight.w900,
                                          color: fgColor,
                                        ),
                                      ),
                                      if (widget.characterTitle.trim().isNotEmpty)
                                        Text(
                                          widget.characterTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.8,
                                            color: subColor,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: borderColor.withValues(alpha: 0.2),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: borderColor.withValues(alpha: 0.65),
                                    ),
                                  ),
                                  child: Text(
                                    '墨屿剧场',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      fontWeight: FontWeight.w800,
                                      color: fgColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Text(
                              '“',
                              style: TextStyle(
                                fontSize: 32,
                                height: 0.7,
                                fontWeight: FontWeight.w900,
                                color: borderColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _quoteCtrl.text.trim().isEmpty
                                  ? '「此刻星光恰好落在你的肩头。」'
                                  : _quoteCtrl.text.trim(),
                              style: TextStyle(
                                fontSize: 15,
                                height: 1.72,
                                fontWeight: FontWeight.w500,
                                color: fgColor,
                              ),
                            ),
                            if (_showStamp) ...[
                              const SizedBox(height: 16),
                              Container(
                                height: 1,
                                color: borderColor.withValues(alpha: 0.35),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      widget.status != null
                                          ? '📍 ${widget.status!.location}  |  ${widget.status!.timeText}'
                                          : '✦ 墨屿酒馆 · 珍藏名场面',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.2,
                                        color: subColor,
                                      ),
                                    ),
                                  ),
                                  if (widget.status != null)
                                    Text(
                                      '♥ ${widget.status!.affinity}',
                                      style: TextStyle(
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w800,
                                        color: borderColor,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _quoteCtrl,
                      maxLines: 3,
                      minLines: 2,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(fontSize: 12.8, color: tokens.primaryText),
                      decoration: InputDecoration(
                        labelText: '可自由裁剪/微调展示台词',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Material(
                      type: MaterialType.transparency,
                      child: SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: _showStamp,
                        onChanged: (v) => setState(() => _showStamp = v),
                        title: Text(
                          '底部显示地点、时间与好感印章',
                          style: TextStyle(
                            fontSize: 12.8,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.end,
                      children: [
                        if (widget.onAlsoSavePolaroid != null)
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onAlsoSavePolaroid!();
                            },
                            icon: const Icon(Icons.photo_camera_rounded, size: 16),
                            label: const Text('冲印拍立得'),
                          ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: _quoteCtrl.text.trim()),
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('已复制精选金句文本')),
                              );
                            }
                          },
                          icon: const Icon(Icons.content_copy_rounded, size: 16),
                          label: const Text('复制文案'),
                        ),
                        FilledButton.icon(
                          key: const Key('quote_poster_export_btn'),
                          onPressed: _exporting ? null : _exportPng,
                          style: FilledButton.styleFrom(
                            backgroundColor: widget.accentColor,
                            foregroundColor: Colors.white,
                          ),
                          icon: _exporting
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.download_rounded, size: 17),
                          label: Text(_exporting ? '渲染中…' : '保存高清 PNG'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 4. 氛围白噪音 & 场景天气粒子联动控制台（聊天剧场 & 自习室共用）
// ═══════════════════════════════════════════════════════════════════

Future<void> showAmbientStageSheet(
  BuildContext context, {
  required Color accentColor,
  DetectedSceneAmbient? detectedScene,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AmbientStageSheet(
      accentColor: accentColor,
      detectedScene: detectedScene,
    ),
  );
}

class _AmbientStageSheet extends StatelessWidget {
  const _AmbientStageSheet({
    required this.accentColor,
    this.detectedScene,
  });

  final Color accentColor;
  final DetectedSceneAmbient? detectedScene;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return ValueListenableBuilder<AmbientSoundState>(
      valueListenable: AmbientSoundController.instance,
      builder: (ctx, state, _) {
        return SafeArea(
          top: false,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Container(
                key: const Key('ambient_stage_sheet'),
                margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                decoration: BoxDecoration(
                  color: tokens.surfaceElevated.withValues(alpha: 0.97),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: accentColor.withValues(alpha: 0.38),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.waves_rounded, color: accentColor, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '沉浸氛围 · 场景天气与白噪音',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                    if (detectedScene != null) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: accentColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: accentColor.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          children: [
                            Text(
                              detectedScene!.emoji,
                              style: const TextStyle(fontSize: 18),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '当前剧情识别氛围：${detectedScene!.label}',
                                style: TextStyle(
                                  fontSize: 12.6,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => AmbientSoundController.instance
                                  .selectTrack(detectedScene!.recommendedTrack),
                              child: Text(
                                '配${detectedScene!.recommendedTrack.label}',
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Material(
                      type: MaterialType.transparency,
                      child: SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: state.autoSceneWeather,
                        onChanged: (v) => AmbientSoundController.instance
                            .setAutoSceneWeather(v),
                        title: Text(
                          '根据最新剧情自动切换天气粒子（雨/雪/樱/萤火）',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '🎧 离线环境白噪音（聊天剧场与自习室共享）',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: AmbientSoundTrack.values.map((track) {
                        final selected = state.track == track;
                        return ChoiceChip(
                          key: Key('ambient_track_${track.id}'),
                          selected: selected,
                          selectedColor: accentColor.withValues(alpha: 0.22),
                          label: Text('${track.emoji} ${track.label}'),
                          onSelected: (_) =>
                              AmbientSoundController.instance.selectTrack(track),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(
                          Icons.volume_down_rounded,
                          size: 18,
                          color: tokens.secondaryText,
                        ),
                        Expanded(
                          child: Slider(
                            value: state.volume,
                            min: 0.05,
                            max: 1.0,
                            activeColor: accentColor,
                            onChanged: (v) =>
                                AmbientSoundController.instance.setVolume(v),
                          ),
                        ),
                        Text(
                          '${(state.volume * 100).round()}%',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
