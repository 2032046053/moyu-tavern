import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../chat/presentation/widgets/preset_choice_card.dart';
import '../../play_modes/domain/play_mode_models.dart';
import '../domain/fun_mode_models.dart';

/// 公共快捷弹窗：把酒馆/伴侣聊天里的任意台词一键定格成高定「📸 心动拍立得纪念卡」
Future<PolaroidMemoryModel?> showCreatePolaroidSheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  required Color accentColor,
  String portraitUrl = '',
  String initialQuote = '',
  String source = 'tavern',
}) {
  return showModalBottomSheet<PolaroidMemoryModel>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _CreatePolaroidSheet(
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      portraitUrl: portraitUrl,
      initialQuote: PresetChoiceParser.stripChoiceBlocks(initialQuote),
      source: source,
    ),
  );
}

class _CreatePolaroidSheet extends StatefulWidget {
  const _CreatePolaroidSheet({
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    required this.portraitUrl,
    required this.initialQuote,
    required this.source,
  });

  final String characterId;
  final String characterName;
  final Color accentColor;
  final String portraitUrl;
  final String initialQuote;
  final String source;

  @override
  State<_CreatePolaroidSheet> createState() => _CreatePolaroidSheetState();
}

class _CreatePolaroidSheetState extends State<_CreatePolaroidSheet> {
  late final TextEditingController _quoteCtrl =
      TextEditingController(text: widget.initialQuote.trim());
  final TextEditingController _locationCtrl = TextEditingController();
  String _frameStyle = 'classic';
  bool _saving = false;

  @override
  void dispose() {
    _quoteCtrl.dispose();
    _locationCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final q = _quoteCtrl.text.trim();
    if (q.isEmpty || _saving) return;
    HapticFeedback.mediumImpact();
    setState(() => _saving = true);
    final created = await FunModesApiService.instance.createPolaroid(
      characterId: widget.characterId,
      characterName: widget.characterName,
      accentColor: widget.accentColor,
      portraitUrl: widget.portraitUrl,
      quote: q,
      locationStamp: _locationCtrl.text.trim(),
      frameStyle: _frameStyle,
      source: widget.source,
    );
    if (!mounted) return;
    Navigator.of(context).pop(created);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final accent = widget.accentColor;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 540,
              maxHeight: MediaQuery.sizeOf(context).height * 0.85,
            ),
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.97),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: accent.withValues(alpha: 0.42)),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '📸 定格心动拍立得 · ${widget.characterName}',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '冲印后 ${widget.characterName} 会在照片白边上亲笔写下一句纪念批注！',
                      style: TextStyle(fontSize: 12.2, color: tokens.secondaryText),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _quoteCtrl,
                      maxLines: 3,
                      decoration: InputDecoration(
                        labelText: '心动名场面金句',
                        filled: true,
                        fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _locationCtrl,
                      decoration: InputDecoration(
                        labelText: '地点邮戳（留空自动生成，如：雨夜酒馆露台）',
                        isDense: true,
                        filled: true,
                        fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final st in const [
                          ('classic', '🤍 经典白边'),
                          ('sakura', '🌸 樱花粉框'),
                          ('midnight', '🌌 星夜黑金'),
                          ('gold', '✨ 复古鎏金'),
                        ])
                          ChoiceChip(
                            label: Text(st.$2),
                            selected: _frameStyle == st.$1,
                            onSelected: (_) => setState(() => _frameStyle = st.$1),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const Key('polaroid_confirm_create_btn'),
                        onPressed: _saving ? null : _submit,
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: _saving
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.camera_alt_rounded, size: 18),
                        label: Text(_saving ? '显影冲印中…' : '咔嚓！冲印并收入纪念册'),
                      ),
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

/// 羁绊成就墙 & 心动拍立得纪念册（路由 `/memories`）
class MemoriesAndAchievementsScreen extends ConsumerStatefulWidget {
  const MemoriesAndAchievementsScreen({super.key});

  @override
  ConsumerState<MemoriesAndAchievementsScreen> createState() =>
      _MemoriesAndAchievementsScreenState();
}

class _MemoriesAndAchievementsScreenState
    extends ConsumerState<MemoriesAndAchievementsScreen> {
  MemoriesOverviewModel? _overview;
  bool _loading = true;
  int _tab = 0; // 0: 拍立得纪念册, 1: 羁绊成就墙

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final data = await FunModesApiService.instance.fetchMemoriesOverview();
    if (!mounted) return;
    setState(() {
      _overview = data;
      _loading = false;
    });
  }

  Future<void> _createManualPolaroid(List<CharacterCardModel> chars) async {
    if (chars.isEmpty) return;
    final ch = chars.first;
    final created = await showCreatePolaroidSheet(
      context,
      characterId: ch.id,
      characterName: ch.name,
      accentColor: ch.accentColor,
      portraitUrl: ch.portraitAssetOrUrl ?? '',
      initialQuote: ch.openingMessage,
      source: 'manual',
    );
    if (created != null && mounted) {
      setState(() {
        final cur = _overview;
        if (cur != null) {
          _overview = MemoriesOverviewModel(
            polaroids: [created, ...cur.polaroids],
            achievements: cur.achievements,
            unlockedCount: cur.unlockedCount,
            totalAchievements: cur.totalAchievements,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final chars = ref.watch(characterListProvider);
    final isCompact = MediaQuery.sizeOf(context).width < 540;
    final ov = _overview;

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
          '羁绊纪念册 & 成就墙',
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
              key: const Key('memories_new_polaroid_btn'),
              onPressed: chars.isEmpty ? null : () => _createManualPolaroid(chars),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.accent,
                foregroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 10 : 14,
                  vertical: 8,
                ),
              ),
              icon: const Icon(Icons.camera_alt_rounded, size: 16),
              label: Text(isCompact ? '拍一张' : '定格拍立得'),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: _loading || ov == null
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
                          label: Text('📸 拍立得相册 (${ov.polaroids.length})'),
                        ),
                        ButtonSegment(
                          value: 1,
                          label: Text(
                            '🏅 成就勋章 (${ov.unlockedCount}/${ov.totalAchievements})',
                          ),
                        ),
                      ],
                      selected: {_tab},
                      onSelectionChanged: (s) => setState(() => _tab = s.first),
                    ),
                    const SizedBox(height: 16),
                    if (_tab == 0)
                      _buildPolaroidGallery(tokens, ov.polaroids, chars)
                    else
                      _buildAchievementsWall(tokens, ov),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildPolaroidGallery(
    TavernThemeTokens tokens,
    List<PolaroidMemoryModel> items,
    List<CharacterCardModel> chars,
  ) {
    if (items.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 38),
        decoration: BoxDecoration(
          color: tokens.surfaceGlass.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: tokens.glassBorder),
        ),
        child: Column(
          children: [
            const Text('📸', style: TextStyle(fontSize: 42)),
            const SizedBox(height: 10),
            Text(
              '纪念相册还没有第一张拍立得',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '在酒馆或伴侣聊天里遇到心动台词时可一键定格，也可以现在先为喜欢的主角冲印第一张纪念相片！',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.6,
                color: tokens.secondaryText,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 16),
            if (chars.isNotEmpty)
              FilledButton.icon(
                onPressed: () => _createManualPolaroid(chars),
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accent,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.camera_alt_rounded, size: 17),
                label: const Text('冲印第一张拍立得'),
              ),
          ],
        ),
      );
    }

    return Wrap(
      spacing: 16,
      runSpacing: 16,
      children: [
        for (final p in items) _buildPolaroidCard(tokens, p),
      ],
    );
  }

  Widget _buildPolaroidCard(
    TavernThemeTokens tokens,
    PolaroidMemoryModel p,
  ) {
    final (Color bg, Color fg, Color sub) = switch (p.frameStyle) {
      'midnight' => (const Color(0xFF14182B), Colors.white, const Color(0xFFCBD5E1)),
      'sakura' => (const Color(0xFFFFF1F5), const Color(0xFF3F1D2B), const Color(0xFF9D4E6B)),
      'gold' => (const Color(0xFFFCF6E6), const Color(0xFF3B2A14), const Color(0xFF8C6239)),
      _ => (const Color(0xFFFAFAFA), const Color(0xFF1F2329), const Color(0xFF64748B)),
    };

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.accentColor.withValues(alpha: 0.35)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: tokens.isDark ? 0.34 : 0.12),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 上方取景框
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    TavernPortraitImage(
                      source: p.portraitUrl,
                      enableVideo: false,
                      enableAnimation: false,
                      fit: BoxFit.cover,
                      alignment: const Alignment(0, -0.35),
                    ),
                    Positioned(
                      right: 8,
                      top: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.56),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${p.moodEmoji} ${p.locationStamp}',
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '「${p.quote}」',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.2,
                height: 1.52,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '✍️ ${p.handwrittenNote}',
              style: TextStyle(
                fontSize: 12.2,
                fontStyle: FontStyle.italic,
                height: 1.45,
                color: p.accentColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${p.characterName} · ${formatPlayRelativeTime(p.createdAt)}',
                    style: TextStyle(fontSize: 11, color: sub),
                  ),
                ),
                InkWell(
                  onTap: () async {
                    setState(() {
                      final cur = _overview!;
                      _overview = MemoriesOverviewModel(
                        polaroids:
                            cur.polaroids.where((x) => x.id != p.id).toList(),
                        achievements: cur.achievements,
                        unlockedCount: cur.unlockedCount,
                        totalAchievements: cur.totalAchievements,
                      );
                    });
                    await FunModesApiService.instance.deletePolaroid(p.id);
                  },
                  child: Icon(Icons.delete_outline_rounded, size: 17, color: sub),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAchievementsWall(
    TavernThemeTokens tokens,
    MemoriesOverviewModel ov,
  ) {
    final ratio = ov.totalAchievements > 0
        ? ov.unlockedCount / ov.totalAchievements
        : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: tokens.accent.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '🏆 墨屿羁绊总进度',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${ov.unlockedCount} / ${ov.totalAchievements} 已点亮',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: tokens.accent,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: ratio.clamp(0.0, 1.0),
                  minHeight: 8,
                  color: tokens.accent,
                  backgroundColor: tokens.glassBorder,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        for (final ach in ov.achievements)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: ach.unlocked
                  ? const Color(0xFFF59E0B).withValues(alpha: 0.14)
                  : tokens.surfaceGlass.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: ach.unlocked
                    ? const Color(0xFFF59E0B).withValues(alpha: 0.5)
                    : tokens.glassBorder,
              ),
            ),
            child: Row(
              children: [
                Text(
                  ach.emoji,
                  style: TextStyle(
                    fontSize: 26,
                    color: ach.unlocked ? null : Colors.grey,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ach.title,
                        style: TextStyle(
                          fontSize: 14.2,
                          fontWeight: FontWeight.w800,
                          color: tokens.primaryText,
                        ),
                      ),
                      Text(
                        ach.desc,
                        style: TextStyle(
                          fontSize: 12.2,
                          color: tokens.secondaryText,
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
                    color: ach.unlocked
                        ? const Color(0xFF10B981)
                        : tokens.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    ach.unlocked ? '已解锁' : '${ach.progress}/${ach.target}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: ach.unlocked ? Colors.white : tokens.secondaryText,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
