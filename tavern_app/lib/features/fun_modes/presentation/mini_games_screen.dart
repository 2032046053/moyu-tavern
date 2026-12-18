import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/fun_mode_models.dart';

/// 酒馆微醺小游戏厅（路由 `/mini-games`）：
/// 1. 真心话大冒险（纯爱日常 / 暧昧心跳 / 辛辣修罗场三档尺度，轮流接招或自答评分）
/// 2. 心有灵犀默契大考验（3 题情景二选一，揭晓角色傲娇解释与默契度报告卡）
/// 3. 角色塔罗占卜师（22 大阿卡纳正逆位 + 角色专属口吻解牌 + 今日幸运签）
class MiniGamesScreen extends ConsumerStatefulWidget {
  const MiniGamesScreen({super.key});

  @override
  ConsumerState<MiniGamesScreen> createState() => _MiniGamesScreenState();
}

class _MiniGamesScreenState extends ConsumerState<MiniGamesScreen> {
  int _gameTab = 0; // 0: 真心话大冒险, 1: 默契考验, 2: 塔罗占卜
  String? _selectedCharId;

  // 真心话大冒险状态
  String _todMode = 'truth';
  String _todSpice = 'flirty';
  String _todTurn = 'character';
  final TextEditingController _todAnswerCtrl = TextEditingController();
  bool _todLoading = false;
  TruthOrDareResult? _todResult;

  // 默契大考验状态
  bool _quizLoading = false;
  List<ChemistryQuizQuestion> _quizQuestions = const <ChemistryQuizQuestion>[];
  final Map<String, String> _quizPicks = <String, String>{};

  // 塔罗占卜状态
  final TextEditingController _tarotQuestionCtrl = TextEditingController();
  bool _tarotLoading = false;
  TarotReadingResult? _tarotResult;

  @override
  void dispose() {
    _todAnswerCtrl.dispose();
    _tarotQuestionCtrl.dispose();
    super.dispose();
  }

  CharacterCardModel _activeCharacter(List<CharacterCardModel> chars) {
    if (_selectedCharId != null) {
      for (final c in chars) {
        if (c.id == _selectedCharId) return c;
      }
    }
    return chars.first;
  }

  Future<void> _playTruthOrDare(CharacterCardModel ch) async {
    if (_todLoading) return;
    HapticFeedback.lightImpact();
    setState(() => _todLoading = true);
    final res = await FunModesApiService.instance.playTruthOrDare(
      characterId: ch.id,
      characterName: ch.name,
      mode: _todMode,
      spice: _todSpice,
      turn: _todTurn,
      userAnswer: _todTurn == 'user' ? _todAnswerCtrl.text.trim() : '',
    );
    if (!mounted) return;
    setState(() {
      _todResult = res;
      _todLoading = false;
    });
  }

  Future<void> _startQuiz(CharacterCardModel ch) async {
    if (_quizLoading) return;
    setState(() {
      _quizLoading = true;
      _quizPicks.clear();
    });
    final qs = await FunModesApiService.instance.generateQuiz(
      characterId: ch.id,
      characterName: ch.name,
    );
    if (!mounted) return;
    setState(() {
      _quizQuestions = qs;
      _quizLoading = false;
    });
  }

  Future<void> _drawTarot(CharacterCardModel ch) async {
    if (_tarotLoading) return;
    HapticFeedback.mediumImpact();
    setState(() => _tarotLoading = true);
    final res = await FunModesApiService.instance.drawTarot(
      characterId: ch.id,
      characterName: ch.name,
      question: _tarotQuestionCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _tarotResult = res;
      _tarotLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final chars = ref.watch(characterListProvider);
    if (chars.isEmpty) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        appBar: AppBar(title: const Text('酒馆微醺小游戏厅')),
        body: const Center(child: Text('请先在酒馆书架准备至少一位角色卡')),
      );
    }
    final activeChar = _activeCharacter(chars);
    final accent = activeChar.accentColor;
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
          '酒馆微醺小游戏厅',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              isCompact ? 12 : 20,
              12,
              isCompact ? 12 : 20,
              28,
            ),
            children: [
              // 顶部角色挑选条
              Text(
                '选择今晚陪玩角色',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 44,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: chars.length.clamp(0, 14),
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final ch = chars[idx];
                    final selected = ch.id == activeChar.id;
                    return ChoiceChip(
                      avatar: ClipOval(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: TavernPortraitImage(
                            source: ch.portraitAssetOrUrl,
                            enableVideo: false,
                            enableAnimation: false,
                            maxDecodeWidth: 80,
                          ),
                        ),
                      ),
                      label: Text(ch.name),
                      selected: selected,
                      onSelected: (_) => setState(() {
                        _selectedCharId = ch.id;
                        _todResult = null;
                        _quizQuestions = const <ChemistryQuizQuestion>[];
                        _quizPicks.clear();
                        _tarotResult = null;
                      }),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),
              // 3 大玩法切换栏
              SegmentedButton<int>(
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 6),
                  ),
                ),
                segments: const [
                  ButtonSegment(
                    value: 0,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('🥂 真心话大冒险'),
                    ),
                  ),
                  ButtonSegment(
                    value: 1,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('💞 默契考验'),
                    ),
                  ),
                  ButtonSegment(
                    value: 2,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('🔮 塔罗占卜'),
                    ),
                  ),
                ],
                selected: {_gameTab},
                onSelectionChanged: (s) => setState(() => _gameTab = s.first),
              ),
              const SizedBox(height: 16),
              if (_gameTab == 0)
                _buildTruthOrDareTab(tokens, activeChar, accent)
              else if (_gameTab == 1)
                _buildQuizTab(tokens, activeChar, accent)
              else
                _buildTarotTab(tokens, activeChar, accent),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTruthOrDareTab(
    TavernThemeTokens tokens,
    CharacterCardModel ch,
    Color accent,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: accent.withValues(alpha: 0.34)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '🥂 与「${ch.name}」来一轮微醺真心话大冒险',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('💬 真心话'),
                    selected: _todMode == 'truth',
                    onSelected: (_) => setState(() => _todMode = 'truth'),
                  ),
                  ChoiceChip(
                    label: const Text('⚡ 大冒险'),
                    selected: _todMode == 'dare',
                    onSelected: (_) => setState(() => _todMode = 'dare'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '氛围尺度',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final item in const [
                    ('sweet', '🌸 纯爱日常'),
                    ('flirty', '💘 暧昧心跳'),
                    ('spicy', '🔥 辛辣修罗场'),
                  ])
                    ChoiceChip(
                      label: Text(item.$2),
                      selected: _todSpice == item.$1,
                      onSelected: (_) => setState(() => _todSpice = item.$1),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: Text('🎯 轮到 ${ch.name} 接招'),
                    selected: _todTurn == 'character',
                    onSelected: (_) => setState(() => _todTurn = 'character'),
                  ),
                  ChoiceChip(
                    label: Text('🙋 我来答题让 ${ch.name} 打分'),
                    selected: _todTurn == 'user',
                    onSelected: (_) => setState(() => _todTurn = 'user'),
                  ),
                ],
              ),
              if (_todTurn == 'user') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _todAnswerCtrl,
                  decoration: InputDecoration(
                    hintText: '写下你的真心话或大冒险表白，看看 TA 会给多少心动分…',
                    filled: true,
                    fillColor: tokens.surfaceElevated.withValues(alpha: 0.65),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: tokens.glassBorder),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('minigame_tod_play_btn'),
                  onPressed: _todLoading ? null : () => _playTruthOrDare(ch),
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  icon: _todLoading
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.casino_rounded, size: 18),
                  label: Text(_todTurn == 'user' ? '提交答案 · 让 TA 点评打分' : '转动酒瓶 · 抽取挑战！'),
                ),
              ),
            ],
          ),
        ),
        if (_todResult != null) ...[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  accent.withValues(alpha: tokens.isDark ? 0.22 : 0.12),
                  tokens.secondaryAccent
                      .withValues(alpha: tokens.isDark ? 0.16 : 0.08),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: accent.withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${_todResult!.reactionTag} · 心动 ${_todResult!.score}分',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '题目：${_todResult!.prompt}',
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _todResult!.reply,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.68,
                    color: tokens.primaryText,
                  ),
                ),
                if (_todResult!.bonusLine.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '✨ ${_todResult!.bonusLine}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildQuizTab(
    TavernThemeTokens tokens,
    CharacterCardModel ch,
    Color accent,
  ) {
    final answeredAll = _quizQuestions.isNotEmpty &&
        _quizPicks.length >= _quizQuestions.length;
    final hitCount = _quizQuestions
        .where((q) => _quizPicks[q.id] == q.correctOption)
        .length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              const Text('💞', style: TextStyle(fontSize: 26)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '心有灵犀 · 和「${ch.name}」测测默契度',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '猜猜面对这 3 个浪漫/离谱瞬间，TA 会怎么选！',
                      style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                    ),
                  ],
                ),
              ),
              FilledButton(
                key: const Key('minigame_quiz_start_btn'),
                onPressed: _quizLoading ? null : () => _startQuiz(ch),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                ),
                child: Text(
                  _quizLoading
                      ? '出题中…'
                      : (_quizQuestions.isEmpty ? '开始测试' : '换一组题'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < _quizQuestions.length; i++) ...[
          (() {
            final q = _quizQuestions[i];
            final pick = _quizPicks[q.id];
            final revealed = pick != null;
            final isRight = pick == q.correctOption;
            return Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: tokens.surfaceGlass.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: revealed
                      ? (isRight
                          ? const Color(0xFF10B981)
                          : const Color(0xFFF59E0B))
                      : tokens.glassBorder,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Q${i + 1}. ${q.question}',
                    style: TextStyle(
                      fontSize: 14.2,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final opt in [
                    ('A', q.optionA),
                    ('B', q.optionB),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          key: Key('quiz_opt_${q.id}_${opt.$1}'),
                          onPressed: revealed
                              ? null
                              : () => setState(() => _quizPicks[q.id] = opt.$1),
                          style: OutlinedButton.styleFrom(
                            alignment: Alignment.centerLeft,
                            backgroundColor: revealed && opt.$1 == q.correctOption
                                ? const Color(0xFF10B981).withValues(alpha: 0.16)
                                : (pick == opt.$1
                                    ? accent.withValues(alpha: 0.14)
                                    : null),
                            side: BorderSide(
                              color: revealed && opt.$1 == q.correctOption
                                  ? const Color(0xFF10B981)
                                  : tokens.glassBorder,
                            ),
                          ),
                          child: Text(
                            '${opt.$1}. ${opt.$2}',
                            style: TextStyle(color: tokens.primaryText),
                          ),
                        ),
                      ),
                    ),
                  if (revealed) ...[
                    const SizedBox(height: 6),
                    Text(
                      '${isRight ? '🎯 猜中啦！' : '🤭 差一点！'} ${ch.name} 选了 ${q.correctOption}：「${q.characterReason}」',
                      style: TextStyle(
                        fontSize: 12.6,
                        fontWeight: FontWeight.w700,
                        color: isRight
                            ? const Color(0xFF10B981)
                            : const Color(0xFFF59E0B),
                      ),
                    ),
                  ],
                ],
              ),
            );
          })(),
        ],
        if (answeredAll)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: accent.withValues(alpha: 0.5)),
            ),
            child: Text(
              '🏆 默契度报告：答对 $hitCount/${_quizQuestions.length} 题 · ${hitCount == _quizQuestions.length ? '灵魂伴侣 100%！连 TA 藏在心底的小习惯你都一清二楚！' : '欢喜冤家 · 再多聊聊就能彻底拿捏 TA 的心思啦！'}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: tokens.primaryText,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTarotTab(
    TavernThemeTokens tokens,
    CharacterCardModel ch,
    Color accent,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFFA855F7).withValues(alpha: 0.42)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '🔮 占卜师「${ch.name}」的 22 大阿卡纳塔罗馆',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '默念你最想知道的事，由 ${ch.name} 亲自替你抽牌并用 TA 专属的性格为你解牌！',
                style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _tarotQuestionCtrl,
                decoration: InputDecoration(
                  hintText: '想占卜什么？（例如：今日运势、抽卡欧气、恋爱桃花、工作顺利吗）',
                  filled: true,
                  fillColor: tokens.surfaceElevated.withValues(alpha: 0.65),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('minigame_tarot_draw_btn'),
                  onPressed: _tarotLoading ? null : () => _drawTarot(ch),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF9333EA),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  icon: _tarotLoading
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.auto_awesome_rounded, size: 18),
                  label: const Text('洗牌抽取今日塔罗'),
                ),
              ),
            ],
          ),
        ),
        if (_tarotResult != null) ...[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  const Color(0xFF4C1D95)
                      .withValues(alpha: tokens.isDark ? 0.55 : 0.16),
                  accent.withValues(alpha: tokens.isDark ? 0.25 : 0.12),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: const Color(0xFFD946EF).withValues(alpha: 0.5),
                width: 1.3,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      _tarotResult!.cardEmoji,
                      style: const TextStyle(fontSize: 36),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_tarotResult!.cardNum} · ${_tarotResult!.cardName}（${_tarotResult!.orientation}）',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          Text(
                            '${_tarotResult!.cardEn} · ${_tarotResult!.keyword}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFFE879F9),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '欧气 ${_tarotResult!.luckScore}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFF59E0B),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  _tarotResult!.reading,
                  style: TextStyle(
                    fontSize: 14.4,
                    height: 1.7,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Chip(
                      label: Text('🍀 幸运小物：${_tarotResult!.luckyItem}'),
                    ),
                    Chip(
                      label: Text('💌 叮嘱：${_tarotResult!.luckyTip}'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
