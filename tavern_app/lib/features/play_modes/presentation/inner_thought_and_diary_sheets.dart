import 'package:flutter/material.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../domain/play_mode_models.dart';

bool _isPlayWidgetTestEnv() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

/// 弹出「🔮 TA 此刻的真实心声」双视角潜台词透视弹窗
Future<void> showInnerThoughtSheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  required Color accentColor,
  String? portraitUrl,
  required String messageContent,
  String recentContext = '',
  String source = 'tavern',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _InnerThoughtSheet(
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      portraitUrl: portraitUrl,
      messageContent: messageContent,
      recentContext: recentContext,
      source: source,
    ),
  );
}

class _InnerThoughtSheet extends StatefulWidget {
  const _InnerThoughtSheet({
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    this.portraitUrl,
    required this.messageContent,
    required this.recentContext,
    required this.source,
  });

  final String characterId;
  final String characterName;
  final Color accentColor;
  final String? portraitUrl;
  final String messageContent;
  final String recentContext;
  final String source;

  @override
  State<_InnerThoughtSheet> createState() => _InnerThoughtSheetState();
}

class _InnerThoughtSheetState extends State<_InnerThoughtSheet>
    with SingleTickerProviderStateMixin {
  InnerThoughtResult? _result;
  bool _loading = true;
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    if (!_isPlayWidgetTestEnv()) {
      _pulseCtrl.repeat(reverse: true);
    }
    _load();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await PlayModesApiService.instance.peekInnerThought(
      characterId: widget.characterId,
      characterName: widget.characterName,
      messageContent: widget.messageContent,
      recentContext: widget.recentContext,
      source: widget.source,
    );
    if (!mounted) return;
    setState(() {
      _result = res;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final accent = widget.accentColor;
    final cleanQuote = widget.messageContent
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final shortQuote =
        cleanQuote.length > 72 ? '${cleanQuote.substring(0, 72)}…' : cleanQuote;

    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: tokens.isDark ? 0.96 : 0.98),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: accent.withValues(alpha: 0.42), width: 1.2),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: tokens.isDark ? 0.22 : 0.14),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: tokens.secondaryText.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      ClipOval(
                        child: SizedBox(
                          width: 42,
                          height: 42,
                          child: TavernPortraitImage(
                            source: widget.portraitUrl,
                            enableVideo: false,
                            enableAnimation: false,
                            maxDecodeWidth: 160,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '🔮 ${widget.characterName} 此刻的真实心声',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '透视表面台词背后藏起来的小心思',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_result != null && !_loading)
                        AnimatedBuilder(
                          animation: _pulseCtrl,
                          builder: (_, __) {
                            final scale = 1.0 + _pulseCtrl.value * 0.08;
                            return Transform.scale(
                              scale: scale,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFB7185)
                                      .withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: const Color(0xFFFB7185)
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Text(
                                  '💓 ${_result!.heartbeat} BPM',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFFB7185),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: tokens.surfaceGlass.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Text(
                      '表面台词：「$shortQuote」',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.2,
                        color: tokens.secondaryText,
                        height: 1.45,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (_loading)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Column(
                          children: [
                            SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: accent,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '正在悄悄聆听 ${widget.characterName} 的心跳与潜台词…',
                              style: TextStyle(
                                fontSize: 12.8,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_result != null) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: accent.withValues(alpha: 0.4)),
                          ),
                          child: Text(
                            '${_result!.moodEmoji} ${_result!.emotionTag}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            accent.withValues(alpha: tokens.isDark ? 0.18 : 0.10),
                            tokens.secondaryAccent
                                .withValues(alpha: tokens.isDark ? 0.14 : 0.07),
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: accent.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        _result!.thought,
                        style: TextStyle(
                          fontSize: 14.8,
                          height: 1.7,
                          fontStyle: FontStyle.italic,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.surfaceGlass.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: tokens.glassBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome_rounded, size: 16, color: accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '隐藏潜台词：${_result!.subtext}',
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w600,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: _load,
                          icon: const Icon(Icons.refresh_rounded, size: 17),
                          label: const Text('换个角度再窥探'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: Colors.white,
                          ),
                          child: const Text('嘘，记在心里'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 弹出「🔒 TA 的秘密日记本」弹窗（结合酒馆剧情与私聊记忆生成第一人称私密心情日记）
Future<void> showCompanionDiarySheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  required Color accentColor,
  String? portraitUrl,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _CompanionDiarySheet(
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      portraitUrl: portraitUrl,
    ),
  );
}

class _CompanionDiarySheet extends StatefulWidget {
  const _CompanionDiarySheet({
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    this.portraitUrl,
  });

  final String characterId;
  final String characterName;
  final Color accentColor;
  final String? portraitUrl;

  @override
  State<_CompanionDiarySheet> createState() => _CompanionDiarySheetState();
}

class _CompanionDiarySheetState extends State<_CompanionDiarySheet> {
  List<CompanionDiaryModel> _entries = const <CompanionDiaryModel>[];
  bool _loading = true;
  bool _generating = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final list = await PlayModesApiService.instance.fetchDiaries(widget.characterId);
      if (!mounted) return;
      setState(() {
        _entries = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _generateNew() async {
    if (_generating) return;
    setState(() => _generating = true);
    try {
      final entry = await PlayModesApiService.instance.generateDiary(
        widget.characterId,
        characterName: widget.characterName,
      );
      if (!mounted) return;
      setState(() {
        _entries = [entry, ..._entries];
        _generating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _generating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('日记本暂时锁着：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final accent = widget.accentColor;
    final maxH = MediaQuery.sizeOf(context).height * 0.84;

    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 620, maxHeight: maxH),
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: tokens.isDark ? 0.96 : 0.98),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: accent.withValues(alpha: 0.36), width: 1.2),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
                  child: Column(
                    children: [
                      Container(
                        width: 38,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: tokens.secondaryText.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      Row(
                        children: [
                          ClipOval(
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: TavernPortraitImage(
                                source: widget.portraitUrl,
                                enableVideo: false,
                                enableAnimation: false,
                                maxDecodeWidth: 160,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '🔒 ${widget.characterName} 的秘密日记本',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                Text(
                                  '结合酒馆剧情与私聊记忆写下的私密心事',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: _generating ? null : _generateNew,
                            style: FilledButton.styleFrom(
                              backgroundColor: accent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            icon: _generating
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.edit_note_rounded, size: 17),
                            label: Text(_generating ? '执笔中…' : '翻开新页'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: tokens.glassBorder),
                Flexible(
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.all(36),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : _entries.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.all(28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text('📔', style: TextStyle(fontSize: 38)),
                                  const SizedBox(height: 10),
                                  Text(
                                    '${widget.characterName} 的日记本还是崭新的一页',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '点击右上角「翻开新页」，偷偷看看 TA 结合最近剧情记下了哪些没敢当面说出口的秘密！',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      color: tokens.secondaryText,
                                      height: 1.5,
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  FilledButton.icon(
                                    onPressed: _generating ? null : _generateNew,
                                    style: FilledButton.styleFrom(
                                      backgroundColor: accent,
                                      foregroundColor: Colors.white,
                                    ),
                                    icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                                    label: const Text('偷看今日第一篇秘密日记'),
                                  ),
                                ],
                              ),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                              itemCount: _entries.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 12),
                              itemBuilder: (context, index) {
                                final d = _entries[index];
                                return Container(
                                  padding: const EdgeInsets.all(15),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceGlass.withValues(alpha: 0.7),
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(
                                      color: accent.withValues(alpha: 0.28),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            d.moodEmoji,
                                            style: const TextStyle(fontSize: 18),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              d.title,
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w800,
                                                color: tokens.primaryText,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '羁绊 ${d.intimacySnapshot} · ${formatPlayRelativeTime(d.createdAt)}',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: tokens.secondaryText,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        d.content,
                                        style: TextStyle(
                                          fontSize: 14,
                                          height: 1.72,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                      if (d.secretWhisper.trim().isNotEmpty) ...[
                                        const SizedBox(height: 10),
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 11,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: accent.withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                          child: Text(
                                            '✍️ 纸角悄悄话：${d.secretWhisper}',
                                            style: TextStyle(
                                              fontSize: 12.2,
                                              fontStyle: FontStyle.italic,
                                              color: accent,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              },
                            ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
