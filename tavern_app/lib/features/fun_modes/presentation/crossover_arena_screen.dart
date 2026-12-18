import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/fun_mode_models.dart';

/// 跨次元吃瓜小剧场 / 角色大乱斗（路由 `/arena`）：
/// 任选书架 2~3 位不同世界观角色同台飙戏（偏爱修罗场 / 世纪辩论赛 / 深夜吐槽大会 / 跨次元茶话会），
/// 玩家可随时发弹幕拱火改变战局，并给最戳你的角色颁发「🏆 今日偏爱 MVP」看冠军得意 & 落败者吃醋！
class CrossoverArenaScreen extends ConsumerStatefulWidget {
  const CrossoverArenaScreen({super.key});

  @override
  ConsumerState<CrossoverArenaScreen> createState() =>
      _CrossoverArenaScreenState();
}

class _CrossoverArenaScreenState extends ConsumerState<CrossoverArenaScreen> {
  final List<String> _selectedIds = <String>[];
  String _templateId = 'jealous_war';
  final TextEditingController _topicCtrl = TextEditingController();
  final TextEditingController _danmakuCtrl = TextEditingController();
  final ScrollController _stageScroll = ScrollController();

  final List<ArenaScriptLine> _lines = <ArenaScriptLine>[];
  bool _playing = false;
  String? _mvpId;

  static const List<String> _quickDanmaku = [
    '别吵啦，你们一起夸夸我！',
    '谁今天最会撒娇我选谁！',
    '哇，开始互相揭老底了，继续继续！',
    '这波我站反方，请正方反击！',
  ];

  @override
  void dispose() {
    _topicCtrl.dispose();
    _danmakuCtrl.dispose();
    _stageScroll.dispose();
    super.dispose();
  }

  void _ensureDefaultCast(List<CharacterCardModel> chars) {
    if (_selectedIds.isEmpty && chars.length >= 2) {
      _selectedIds.addAll(chars.take(2).map((c) => c.id));
    }
  }

  List<CharacterCardModel> _selectedCharacters(List<CharacterCardModel> chars) {
    return [
      for (final id in _selectedIds)
        ...chars.where((c) => c.id == id),
    ];
  }

  Future<void> _triggerRound({
    required List<CharacterCardModel> cast,
    String danmaku = '',
    String? mvpCharId,
  }) async {
    if (_playing || cast.length < 2) return;
    HapticFeedback.lightImpact();

    final cleanDanmaku = danmaku.trim();
    setState(() {
      _playing = true;
      if (mvpCharId != null) _mvpId = mvpCharId;
      if (cleanDanmaku.isNotEmpty) {
        _lines.add(
          ArenaScriptLine(
            id: 'dm_${DateTime.now().millisecondsSinceEpoch}',
            characterId: 'user',
            speakerName: '🔥 吃瓜裁判弹幕拱火',
            accentColor: const Color(0xFFF59E0B),
            portraitUrl: '',
            emotionEmoji: '💬',
            content: cleanDanmaku,
            isDanmaku: true,
          ),
        );
      }
    });

    final hist = _lines
        .where((l) => !l.isDanmaku)
        .map((l) => {'speakerName': l.speakerName, 'content': l.content})
        .toList();

    final newLines = await FunModesApiService.instance.playArena(
      characterIds: cast.map((c) => c.id).toList(),
      characterNames: cast.map((c) => c.name).toList(),
      characterColors: cast.map((c) => c.accentColor).toList(),
      templateId: _templateId,
      customTopic: _topicCtrl.text.trim(),
      danmaku: cleanDanmaku,
      mvpCharacterId: mvpCharId,
      history: hist,
    );

    if (!mounted) return;
    setState(() {
      _lines.addAll(newLines);
      _playing = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_stageScroll.hasClients) return;
      _stageScroll.animateTo(
        _stageScroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final chars = ref.watch(characterListProvider);
    _ensureDefaultCast(chars);
    final cast = _selectedCharacters(chars);
    final isCompact = MediaQuery.sizeOf(context).width < 520;

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        backgroundColor: tokens.surfaceGlass.withValues(alpha: 0.85),
        elevation: 0,
        leading: IconButton(
          tooltip: '返回',
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: tokens.primaryText),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          '跨次元吃瓜小剧场',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
        actions: [
          if (_lines.isNotEmpty)
            TextButton.icon(
              onPressed: () => setState(() {
                _lines.clear();
                _mvpId = null;
              }),
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('重置舞台'),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Column(
            children: [
              // 上部选角与舞台主题配置区（可滚动折叠）
              Expanded(
                child: ListView(
                  controller: _stageScroll,
                  padding: EdgeInsets.fromLTRB(
                    isCompact ? 12 : 20,
                    12,
                    isCompact ? 12 : 20,
                    16,
                  ),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: tokens.surfaceGlass.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: tokens.accent.withValues(alpha: 0.34),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '🎬 1. 挑选 2~3 位跨次元角色同台（已选 ${_selectedIds.length}/3）',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: [
                              for (final ch in chars.take(12))
                                FilterChip(
                                  label: Text(ch.name),
                                  selected: _selectedIds.contains(ch.id),
                                  onSelected: (on) {
                                    setState(() {
                                      if (on) {
                                        if (_selectedIds.length < 3) {
                                          _selectedIds.add(ch.id);
                                        }
                                      } else {
                                        _selectedIds.remove(ch.id);
                                      }
                                    });
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '🎭 2. 挑选吃瓜舞台剧本',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final tpl in FunModesApiService.fallbackArenaTemplates)
                                ChoiceChip(
                                  label: Text('${tpl.emoji} ${tpl.title.split(' · ').first}'),
                                  selected: _templateId == tpl.id,
                                  onSelected: (_) =>
                                      setState(() => _templateId = tpl.id),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _topicCtrl,
                            decoration: InputDecoration(
                              hintText: '自定义吃瓜议题（留空则采用默认高能议题）…',
                              isDense: true,
                              filled: true,
                              fillColor:
                                  tokens.surfaceElevated.withValues(alpha: 0.65),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              key: const Key('arena_start_btn'),
                              onPressed: cast.length < 2 || _playing
                                  ? null
                                  : () => _triggerRound(cast: cast),
                              style: FilledButton.styleFrom(
                                backgroundColor: tokens.accent,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              icon: _playing
                                  ? const SizedBox(
                                      width: 15,
                                      height: 15,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.play_arrow_rounded, size: 20),
                              label: Text(
                                _lines.isEmpty ? '🎬 灯光就位 · 开演大乱斗！' : '🍿 继续看下一轮飙戏',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_lines.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      // MVP 偏爱投票条
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '🏆 颁发今日偏爱 MVP：',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: const Color(0xFFF59E0B),
                            ),
                          ),
                          for (final c in cast)
                            ActionChip(
                              key: Key('arena_mvp_${c.id}'),
                              avatar: Icon(
                                _mvpId == c.id
                                    ? Icons.emoji_events_rounded
                                    : Icons.star_border_rounded,
                                size: 16,
                                color: const Color(0xFFF59E0B),
                              ),
                              label: Text(c.name),
                              onPressed: _playing
                                  ? null
                                  : () => _triggerRound(
                                        cast: cast,
                                        mvpCharId: c.id,
                                      ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      for (final line in _lines) ...[
                        if (line.isDanmaku)
                          Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF59E0B)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: const Color(0xFFF59E0B)
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            child: Text(
                              '🔥 裁判弹幕：「${line.content}」',
                              style: TextStyle(
                                fontSize: 12.8,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                          )
                        else
                          Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: tokens.surfaceGlass.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: line.accentColor.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ClipOval(
                                  child: SizedBox(
                                    width: 38,
                                    height: 38,
                                    child: TavernPortraitImage(
                                      source: line.portraitUrl,
                                      enableVideo: false,
                                      enableAnimation: false,
                                      maxDecodeWidth: 120,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${line.speakerName} ${line.emotionEmoji}',
                                        style: TextStyle(
                                          fontSize: 13.2,
                                          fontWeight: FontWeight.w800,
                                          color: line.accentColor,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        line.content,
                                        style: TextStyle(
                                          fontSize: 14,
                                          height: 1.62,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ],
                ),
              ),

              // 底部吃瓜弹幕拱火栏
              if (cast.length >= 2)
                SafeArea(
                  top: false,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    decoration: BoxDecoration(
                      color: tokens.surfaceGlass.withValues(alpha: 0.88),
                      border: Border(top: BorderSide(color: tokens.glassBorder)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: 32,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: _quickDanmaku.length,
                            separatorBuilder: (_, __) => const SizedBox(width: 6),
                            itemBuilder: (_, i) => ActionChip(
                              label: Text(
                                _quickDanmaku[i],
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              onPressed: _playing
                                  ? null
                                  : () => _triggerRound(
                                        cast: cast,
                                        danmaku: _quickDanmaku[i],
                                      ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _danmakuCtrl,
                                textInputAction: TextInputAction.send,
                                onSubmitted: (v) {
                                  if (v.trim().isNotEmpty) {
                                    _danmakuCtrl.clear();
                                    _triggerRound(cast: cast, danmaku: v);
                                  }
                                },
                                decoration: InputDecoration(
                                  hintText: '发一条弹幕拱火搅局，全场立刻接梗…',
                                  isDense: true,
                                  filled: true,
                                  fillColor: tokens.surfaceElevated
                                      .withValues(alpha: 0.72),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: _playing
                                  ? null
                                  : () {
                                      final txt = _danmakuCtrl.text.trim();
                                      if (txt.isEmpty) return;
                                      _danmakuCtrl.clear();
                                      _triggerRound(cast: cast, danmaku: txt);
                                    },
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFFF59E0B),
                                foregroundColor: Colors.black,
                              ),
                              child: const Text('拱火'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
