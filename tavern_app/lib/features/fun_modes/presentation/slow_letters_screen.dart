import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../play_modes/domain/play_mode_models.dart';
import '../domain/fun_mode_models.dart';

/// 墨屿慢递信箱（路由 `/letters`）：
/// 4 款精装信纸手写长信 + 火漆印章拆信仪式 + 随信附赠纪念小信物陈列柜
class SlowLettersScreen extends ConsumerStatefulWidget {
  const SlowLettersScreen({
    super.key,
    this.initialLetters,
  });

  final List<CompanionLetterModel>? initialLetters;

  @override
  ConsumerState<SlowLettersScreen> createState() => _SlowLettersScreenState();
}

class _SlowLettersScreenState extends ConsumerState<SlowLettersScreen> {
  List<CompanionLetterModel> _letters = const <CompanionLetterModel>[];
  bool _loading = true;
  bool _sending = false;
  int _tab = 0; // 0: 全部信件, 1: 纪念信物柜

  @override
  void initState() {
    super.initState();
    if (widget.initialLetters != null) {
      _letters = widget.initialLetters!;
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final items = await FunModesApiService.instance.fetchLetters();
    if (!mounted) return;
    setState(() {
      _letters = items;
      _loading = false;
    });
  }

  Color _paperTint(String style, bool isDark) {
    return switch (style) {
      'parchment' => isDark ? const Color(0xFF2B2118) : const Color(0xFFFDF6E7),
      'starlight' => isDark ? const Color(0xFF151C36) : const Color(0xFFEFF4FF),
      'tea' => isDark ? const Color(0xFF1A2622) : const Color(0xFFF2FAF6),
      _ => isDark ? const Color(0xFF2B1824) : const Color(0xFFFFF3F7),
    };
  }

  String _paperLabel(String style) => switch (style) {
        'parchment' => '📜 羊皮古卷',
        'starlight' => '🌌 星夜蓝笺',
        'tea' => '🍵 暖茶素纸',
        _ => '🌸 樱花手笺',
      };

  Future<void> _openReadLetterDialog(CompanionLetterModel letter) async {
    if (!letter.isOpened) {
      HapticFeedback.mediumImpact();
      setState(() {
        _letters = _letters
            .map((l) => l.id == letter.id ? l.copyWith(isOpened: true) : l)
            .toList();
      });
      await FunModesApiService.instance.markLetterOpened(letter.id);
    }
    if (!mounted) return;
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final paperBg = _paperTint(letter.paperStyle, tokens.isDark);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 600,
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
            ),
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              decoration: BoxDecoration(
                color: paperBg,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: letter.accentColor.withValues(alpha: 0.45),
                  width: 1.3,
                ),
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        ClipOval(
                          child: SizedBox(
                            width: 40,
                            height: 40,
                            child: TavernPortraitImage(
                              source: letter.portraitUrl,
                              enableVideo: false,
                              enableAnimation: false,
                              maxDecodeWidth: 120,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                letter.title,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Text(
                                '${letter.direction == 'from_user' ? '寄给 ${letter.characterName}' : '来自 ${letter.characterName}'} · ${_paperLabel(letter.paperStyle)} · ${formatPlayRelativeTime(letter.createdAt)}',
                                style: TextStyle(
                                  fontSize: 11.8,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: Icon(Icons.close_rounded, color: tokens.secondaryText),
                        ),
                      ],
                    ),
                    const Divider(height: 22),
                    Text(
                      letter.content,
                      style: TextStyle(
                        fontSize: 14.8,
                        height: 1.85,
                        color: tokens.primaryText,
                      ),
                    ),
                    if (letter.postscript.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        letter.postscript,
                        style: TextStyle(
                          fontSize: 13,
                          fontStyle: FontStyle.italic,
                          color: letter.accentColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (letter.keepsakeName.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(13),
                        decoration: BoxDecoration(
                          color: letter.accentColor.withValues(alpha: 0.13),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: letter.accentColor.withValues(alpha: 0.38),
                          ),
                        ),
                        child: Row(
                          children: [
                            Text(
                              letter.keepsakeEmoji,
                              style: const TextStyle(fontSize: 28),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '随信附赠信物 · ${letter.keepsakeName}',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  if (letter.keepsakeNote.isNotEmpty)
                                    Text(
                                      letter.keepsakeNote,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: tokens.secondaryText,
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
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openComposeDialog(List<CharacterCardModel> chars) {
    if (chars.isEmpty) return;
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    String charId = chars.first.id;
    String paperStyle = 'sakura';
    final titleCtrl = TextEditingController();
    final contentCtrl = TextEditingController();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _DisposableModalScope(
        onDispose: () {
          titleCtrl.dispose();
          contentCtrl.dispose();
        },
        child: StatefulBuilder(
        builder: (ctx, setSheetState) {
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
          final activeChar = chars.firstWhere(
            (c) => c.id == charId,
            orElse: () => chars.first,
          );
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 580,
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
                  ),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: activeChar.accentColor.withValues(alpha: 0.42),
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '✍️ 墨屿慢递 · 寄一封手写长信',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '收信人',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: [
                              for (final ch in chars.take(10))
                                ChoiceChip(
                                  label: Text(ch.name),
                                  selected: charId == ch.id,
                                  onSelected: (_) =>
                                      setSheetState(() => charId = ch.id),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '信纸款式',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: [
                              for (final st in const [
                                'sakura',
                                'parchment',
                                'starlight',
                                'tea',
                              ])
                                ChoiceChip(
                                  label: Text(_paperLabel(st)),
                                  selected: paperStyle == st,
                                  onSelected: (_) =>
                                      setSheetState(() => paperStyle = st),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: titleCtrl,
                            decoration: InputDecoration(
                              hintText: '信件标题（可选）',
                              isDense: true,
                              filled: true,
                              fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: contentCtrl,
                            maxLines: 4,
                            decoration: InputDecoration(
                              hintText:
                                  '写下你想倾诉的心事……（留空并点「期待惊喜来信」可让 TA 主动给你写一封！）',
                              filled: true,
                              fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  key: const Key('letters_surprise_btn'),
                                  onPressed: () {
                                    Navigator.of(ctx).pop();
                                    _dispatchLetter(
                                      char: activeChar,
                                      paperStyle: paperStyle,
                                      surpriseOnly: true,
                                    );
                                  },
                                  icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                                  label: const Text('期待惊喜来信'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: FilledButton.icon(
                                  key: const Key('letters_send_submit_btn'),
                                  onPressed: () {
                                    final t = titleCtrl.text.trim();
                                    final c = contentCtrl.text.trim();
                                    Navigator.of(ctx).pop();
                                    _dispatchLetter(
                                      char: activeChar,
                                      paperStyle: paperStyle,
                                      title: t,
                                      content: c,
                                      surpriseOnly: c.isEmpty,
                                    );
                                  },
                                  style: FilledButton.styleFrom(
                                    backgroundColor: activeChar.accentColor,
                                    foregroundColor: Colors.white,
                                  ),
                                  icon: const Icon(Icons.send_rounded, size: 16),
                                  label: const Text('封蜡寄出'),
                                ),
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
        },
        ),
      ),
    );
  }

  Future<void> _dispatchLetter({
    required CharacterCardModel char,
    required String paperStyle,
    String title = '',
    String content = '',
    bool surpriseOnly = false,
  }) async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final res = await FunModesApiService.instance.sendLetter(
        characterId: char.id,
        characterName: char.name,
        accentColor: char.accentColor,
        paperStyle: paperStyle,
        title: title,
        content: content,
        surpriseOnly: surpriseOnly,
      );
      if (!mounted) return;
      setState(() {
        final next = <CompanionLetterModel>[
          res.reply,
          if (res.sent != null) res.sent!,
          ..._letters,
        ];
        _letters = next;
        _sending = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('💌 收到来自「${char.name}」的火漆手写长信，点击拆封！')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('寄信失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final chars = ref.watch(characterListProvider);
    final isCompact = MediaQuery.sizeOf(context).width < 520;
    final keepsakes = _letters
        .where((l) => l.direction == 'to_user' && l.keepsakeName.isNotEmpty)
        .toList();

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
          '墨屿慢递信箱',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const Key('letters_compose_btn'),
              onPressed: _sending || chars.isEmpty
                  ? null
                  : () => _openComposeDialog(chars),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.accent,
                foregroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 10 : 14,
                  vertical: 8,
                ),
              ),
              icon: _sending
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.mail_outline_rounded, size: 17),
              label: Text(isCompact ? '写信' : '写信 / 召唤来信'),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: EdgeInsets.fromLTRB(
                    isCompact ? 12 : 20,
                    12,
                    isCompact ? 12 : 20,
                    28,
                  ),
                  children: [
                    SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: 0,
                          label: Text('💌 往来长信 (${_letters.length})'),
                        ),
                        ButtonSegment(
                          value: 1,
                          label: Text('🎁 信物陈列柜 (${keepsakes.length})'),
                        ),
                      ],
                      selected: {_tab},
                      onSelectionChanged: (s) => setState(() => _tab = s.first),
                    ),
                    const SizedBox(height: 14),
                    if (_tab == 1)
                      _buildKeepsakeCabinet(tokens, keepsakes)
                    else if (_letters.isEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 38,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.surfaceGlass.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Column(
                          children: [
                            const Text('💌', style: TextStyle(fontSize: 42)),
                            const SizedBox(height: 10),
                            Text(
                              '信箱里静悄悄的',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '挑一款信纸给喜欢的角色写封郑重的长信，或者直接收一封带着火漆印章与小信物的惊喜来信吧！',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.8,
                                color: tokens.secondaryText,
                                height: 1.5,
                              ),
                            ),
                            const SizedBox(height: 16),
                            if (chars.isNotEmpty)
                              FilledButton.icon(
                                onPressed: _sending
                                    ? null
                                    : () => _dispatchLetter(
                                          char: chars.first,
                                          paperStyle: 'sakura',
                                          surpriseOnly: true,
                                        ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: tokens.accent,
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                                label: Text('收取「${chars.first.name}」的第一封手写长信'),
                              ),
                          ],
                        ),
                      )
                    else
                      for (final ltr in _letters) ...[
                        _buildLetterCard(tokens, ltr),
                        const SizedBox(height: 12),
                      ],
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildLetterCard(
    TavernThemeTokens tokens,
    CompanionLetterModel ltr,
  ) {
    final sealed = ltr.direction == 'to_user' && !ltr.isOpened;
    return Material(
      color: _paperTint(ltr.paperStyle, tokens.isDark),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: ltr.accentColor.withValues(alpha: sealed ? 0.65 : 0.32),
          width: sealed ? 1.4 : 1.0,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('letter_card_${ltr.id}'),
        onTap: () => _openReadLetterDialog(ltr),
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: ltr.accentColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: Text(
                  sealed ? '🕯️' : (ltr.keepsakeEmoji.isNotEmpty ? ltr.keepsakeEmoji : '✉️'),
                  style: const TextStyle(fontSize: 24),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            ltr.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        if (sealed)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEF4444),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '未拆火漆',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      sealed
                          ? '来自「${ltr.characterName}」的密封手写长信 · 点击拆开火漆阅读并领取附赠信物'
                          : ltr.content.replaceAll('\n', ' '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.6,
                        color: tokens.secondaryText,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_paperLabel(ltr.paperStyle)}${ltr.keepsakeName.isNotEmpty ? ' · 附赠 ${ltr.keepsakeEmoji} ${ltr.keepsakeName}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.4,
                        fontWeight: FontWeight.w700,
                        color: ltr.accentColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKeepsakeCabinet(
    TavernThemeTokens tokens,
    List<CompanionLetterModel> keepsakes,
  ) {
    if (keepsakes.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: tokens.surfaceGlass.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: tokens.glassBorder),
        ),
        child: Center(
          child: Text(
            '还没有收集到随信信物，去拆开一封角色手写长信吧！',
            style: TextStyle(color: tokens.secondaryText),
          ),
        ),
      );
    }
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final k in keepsakes)
          SizedBox(
            width: 240,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tokens.surfaceGlass.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: k.accentColor.withValues(alpha: 0.36)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(k.keepsakeEmoji, style: const TextStyle(fontSize: 28)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          k.keepsakeName,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    k.keepsakeNote,
                    style: TextStyle(
                      fontSize: 12.2,
                      color: tokens.secondaryText,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '赠予者：${k.characterName}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: k.accentColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _DisposableModalScope extends StatefulWidget {
  const _DisposableModalScope({
    required this.onDispose,
    required this.child,
  });

  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_DisposableModalScope> createState() => _DisposableModalScopeState();
}

class _DisposableModalScopeState extends State<_DisposableModalScope> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
