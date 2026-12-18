import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/theme/tavern_theme.dart';
import '../domain/play_mode_models.dart';

/// 呼出「🎲 TRPG 命运骰子检定」弹窗（支持 1D20 / 1D100 / 2D6、属性芯片、DC 难度调节、真实随机判定与一键发送）
Future<void> showTrpgDiceSheet(
  BuildContext context, {
  required Color accentColor,
  required ValueChanged<String> onInsertText,
  required ValueChanged<String> onSendText,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _TrpgDiceSheet(
      accentColor: accentColor,
      onInsertText: onInsertText,
      onSendText: onSendText,
    ),
  );
}

class _TrpgDiceSheet extends StatefulWidget {
  const _TrpgDiceSheet({
    required this.accentColor,
    required this.onInsertText,
    required this.onSendText,
  });

  final Color accentColor;
  final ValueChanged<String> onInsertText;
  final ValueChanged<String> onSendText;

  @override
  State<_TrpgDiceSheet> createState() => _TrpgDiceSheetState();
}

class _TrpgDiceSheetState extends State<_TrpgDiceSheet> {
  static const List<String> _attributes = [
    '魅惑',
    '嘴炮',
    '洞察',
    '潜行',
    '力量',
    '运气',
  ];

  String _diceType = 'd20';
  String _attribute = '魅惑';
  int _modifier = 0;
  int _difficulty = 12;
  final TextEditingController _intentCtrl = TextEditingController();
  bool _rolling = false;
  TrpgRollResult? _result;

  @override
  void dispose() {
    _intentCtrl.dispose();
    super.dispose();
  }

  void _selectDiceType(String next) {
    setState(() {
      _diceType = next;
      if (next == 'd100') {
        _difficulty = 55;
      } else if (next == '2d6') {
        _difficulty = 8;
      } else {
        _difficulty = 12;
      }
      _result = null;
    });
  }

  Future<void> _roll() async {
    if (_rolling) return;
    HapticFeedback.mediumImpact();
    setState(() => _rolling = true);
    final res = await PlayModesApiService.instance.rollTrpgDice(
      diceType: _diceType,
      attribute: _attribute,
      modifier: _modifier,
      difficulty: _difficulty,
      actionIntent: _intentCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _result = res;
      _rolling = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final accent = widget.accentColor;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final maxDc = _diceType == 'd100' ? 95 : (_diceType == '2d6' ? 12 : 22);
    final minDc = _diceType == 'd100' ? 15 : (_diceType == '2d6' ? 4 : 5);

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 560,
              maxHeight: MediaQuery.sizeOf(context).height * 0.86,
            ),
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.97),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: accent.withValues(alpha: 0.38), width: 1.2),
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
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: tokens.secondaryText.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '🎲 TRPG 命运骰子检定',
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                        Text(
                          '真实随机 · 强制影响剧情',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // 骰型选择
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final item in const [
                          ('d20', '🎲 1D20 (DND)'),
                          ('d100', '🎯 1D100 (COC)'),
                          ('2d6', '✨ 2D6 (轻跑团)'),
                        ])
                          ChoiceChip(
                            label: Text(item.$2),
                            selected: _diceType == item.$1,
                            onSelected: (_) => _selectDiceType(item.$1),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // 属性选择
                    Text(
                      '检定属性',
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w700,
                        color: tokens.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final attr in _attributes)
                          ChoiceChip(
                            label: Text(attr),
                            selected: _attribute == attr,
                            onSelected: (_) => setState(() => _attribute = attr),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // 难度与加值调节
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _diceType == 'd100'
                                    ? '目标成功率：≤ $_difficulty'
                                    : '检定难度 DC：$_difficulty',
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Slider(
                                value: _difficulty.toDouble().clamp(
                                      minDc.toDouble(),
                                      maxDc.toDouble(),
                                    ),
                                min: minDc.toDouble(),
                                max: maxDc.toDouble(),
                                divisions: maxDc - minDc,
                                activeColor: accent,
                                onChanged: (v) =>
                                    setState(() => _difficulty = v.round()),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          children: [
                            Text(
                              '属性加值',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.secondaryText,
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _modifier > -5
                                      ? () => setState(() => _modifier--)
                                      : null,
                                  icon: const Icon(Icons.remove_circle_outline_rounded, size: 19),
                                ),
                                Text(
                                  _modifier >= 0 ? '+$_modifier' : '$_modifier',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                    color: accent,
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _modifier < 10
                                      ? () => setState(() => _modifier++)
                                      : null,
                                  icon: const Icon(Icons.add_circle_outline_rounded, size: 19),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                    TextField(
                      controller: _intentCtrl,
                      decoration: InputDecoration(
                        hintText: '描述你想尝试的行动（可选，例如：趁她不备偷偷牵住她的手）',
                        hintStyle: TextStyle(
                          fontSize: 12.5,
                          color: tokens.secondaryText,
                        ),
                        isDense: true,
                        filled: true,
                        fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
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
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const Key('trpg_roll_execute_button'),
                        onPressed: _rolling ? null : _roll,
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: _rolling
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.casino_rounded, size: 19),
                        label: Text(_result == null ? '投掷命运骰子！' : '重新投掷'),
                      ),
                    ),
                    if (_result != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: _result!.tierColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: _result!.tierColor.withValues(alpha: 0.55),
                            width: 1.3,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _result!.tierColor,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    _result!.badge,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '【${_result!.attribute}】${_result!.formula}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _result!.promptSnippet,
                              style: TextStyle(
                                fontSize: 12.2,
                                height: 1.5,
                                color: tokens.secondaryText,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton(
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onInsertText(_result!.promptSnippet);
                                    },
                                    child: const Text('填入输入框'),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: FilledButton(
                                    onPressed: () {
                                      Navigator.of(context).pop();
                                      widget.onSendText(_result!.promptSnippet);
                                    },
                                    style: FilledButton.styleFrom(
                                      backgroundColor: _result!.tierColor,
                                      foregroundColor: Colors.white,
                                    ),
                                    child: const Text('直接带判定发送'),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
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

/// 呼出「🃏 命运突发事件卡」抽卡工坊
Future<void> showTrpgEventCardSheet(
  BuildContext context, {
  String? characterId,
  String recentContext = '',
  required Color accentColor,
  required ValueChanged<String> onInsertText,
  required ValueChanged<String> onSendText,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _TrpgEventCardSheet(
      characterId: characterId,
      recentContext: recentContext,
      accentColor: accentColor,
      onInsertText: onInsertText,
      onSendText: onSendText,
    ),
  );
}

class _TrpgEventCardSheet extends StatefulWidget {
  const _TrpgEventCardSheet({
    this.characterId,
    required this.recentContext,
    required this.accentColor,
    required this.onInsertText,
    required this.onSendText,
  });

  final String? characterId;
  final String recentContext;
  final Color accentColor;
  final ValueChanged<String> onInsertText;
  final ValueChanged<String> onSendText;

  @override
  State<_TrpgEventCardSheet> createState() => _TrpgEventCardSheetState();
}

class _TrpgEventCardSheetState extends State<_TrpgEventCardSheet> {
  TrpgEventCardModel? _card;
  bool _drawing = false;

  @override
  void initState() {
    super.initState();
    _draw(useAi: false);
  }

  Future<void> _draw({required bool useAi}) async {
    if (_drawing) return;
    HapticFeedback.lightImpact();
    setState(() => _drawing = true);
    final card = await PlayModesApiService.instance.drawEventCard(
      characterId: widget.characterId,
      recentContext: widget.recentContext,
      useAi: useAi,
    );
    if (!mounted) return;
    setState(() {
      _card = card;
      _drawing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final accent = widget.accentColor;

    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: 0.97),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: accent.withValues(alpha: 0.38), width: 1.2),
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
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: tokens.secondaryText.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  Text(
                    '🃏 命运突发事件卡',
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '剧情陷入平淡或不知道怎么推进？抽一张高张力突发事件，瞬间引爆氛围！',
                    style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
                  ),
                  const SizedBox(height: 14),
                  if (_drawing)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 34),
                      child: Center(
                        child: CircularProgressIndicator(color: accent),
                      ),
                    )
                  else if (_card != null)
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
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: accent.withValues(alpha: 0.45)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(_card!.emoji, style: const TextStyle(fontSize: 28)),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _card!.title,
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w800,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${_card!.category}${_card!.aiGenerated ? ' · AI 剧情定制' : ' · 剧场精选牌库'}',
                                      style: TextStyle(
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _card!.summary,
                            style: TextStyle(
                              fontSize: 13.8,
                              height: 1.65,
                              color: tokens.primaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('trpg_event_redraw_button'),
                        onPressed: _drawing ? null : () => _draw(useAi: false),
                        icon: const Icon(Icons.shuffle_rounded, size: 17),
                        label: const Text('换一张随机卡'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _drawing ? null : () => _draw(useAi: true),
                        icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                        label: const Text('AI 结合当前剧情抽卡'),
                      ),
                    ],
                  ),
                  if (_card != null && !_drawing) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onInsertText(_card!.promptSnippet);
                            },
                            child: const Text('填入输入框'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onSendText(_card!.promptSnippet);
                            },
                            style: FilledButton.styleFrom(
                              backgroundColor: accent,
                              foregroundColor: Colors.white,
                            ),
                            icon: const Icon(Icons.bolt_rounded, size: 18),
                            label: const Text('立即触发该事件'),
                          ),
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
