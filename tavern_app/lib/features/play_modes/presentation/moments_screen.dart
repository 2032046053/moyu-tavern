import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../companion/presentation/companion_controller.dart';
import '../domain/play_mode_models.dart';

/// 墨屿朋友圈 / 角色动态圈（支持角色发日常动态、点赞、回复评论、好友互串门吃醋修罗场与直达私聊/酒馆剧情）
class MomentsScreen extends ConsumerStatefulWidget {
  const MomentsScreen({
    super.key,
    this.initialMoments,
  });

  /// 测试注入初始动态（为空时自动拉取服务端数据）
  final List<CompanionMomentModel>? initialMoments;

  @override
  ConsumerState<MomentsScreen> createState() => _MomentsScreenState();
}

class _MomentsScreenState extends ConsumerState<MomentsScreen> {
  List<CompanionMomentModel> _moments = const <CompanionMomentModel>[];
  bool _loading = true;
  bool _generating = false;
  bool _allowCrossComments = true;
  String? _selectedCharacterId;
  final TextEditingController _topicCtrl = TextEditingController();
  final Map<String, TextEditingController> _commentCtrls = {};
  final Set<String> _commentingIds = <String>{};

  @override
  void initState() {
    super.initState();
    if (widget.initialMoments != null) {
      _moments = widget.initialMoments!;
      _loading = false;
    } else {
      _loadMoments();
    }
  }

  @override
  void dispose() {
    _topicCtrl.dispose();
    for (final c in _commentCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controllerFor(String momentId) {
    return _commentCtrls.putIfAbsent(momentId, TextEditingController.new);
  }

  Future<void> _loadMoments() async {
    setState(() => _loading = true);
    try {
      final list = await PlayModesApiService.instance.fetchMoments();
      if (!mounted) return;
      setState(() {
        _moments = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _generateMoment() async {
    if (_generating) return;
    setState(() => _generating = true);
    try {
      final created = await PlayModesApiService.instance.generateMoment(
        characterId: _selectedCharacterId,
        allowCrossComments: _allowCrossComments,
        topicHint: _topicCtrl.text.trim(),
      );
      if (!mounted) return;
      _topicCtrl.clear();
      setState(() {
        _moments = [created, ..._moments];
        _generating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _generating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('召唤动态失败：$e')),
      );
    }
  }

  Future<void> _toggleLike(CompanionMomentModel moment) async {
    final previous = moment;
    final optimisticLiked = !moment.likedByUser;
    final optimisticLikes = List<String>.from(moment.likes);
    if (optimisticLiked) {
      if (!optimisticLikes.contains('我')) optimisticLikes.insert(0, '我');
    } else {
      optimisticLikes.remove('我');
    }
    setState(() {
      _moments = _moments
          .map(
            (m) => m.id == moment.id
                ? m.copyWith(likedByUser: optimisticLiked, likes: optimisticLikes)
                : m,
          )
          .toList();
    });
    try {
      final updated = await PlayModesApiService.instance.toggleMomentLike(moment.id);
      if (!mounted) return;
      setState(() {
        _moments = _moments.map((m) => m.id == updated.id ? updated : m).toList();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _moments = _moments.map((m) => m.id == previous.id ? previous : m).toList();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('点赞同步失败：$e')),
      );
    }
  }

  Future<void> _submitComment(CompanionMomentModel moment) async {
    final ctrl = _controllerFor(moment.id);
    final text = ctrl.text.trim();
    if (text.isEmpty || _commentingIds.contains(moment.id)) return;
    setState(() => _commentingIds.add(moment.id));
    ctrl.clear();
    try {
      final updated = await PlayModesApiService.instance.commentMoment(
        moment.id,
        text,
        allowCrossComments: _allowCrossComments,
      );
      if (!mounted) return;
      setState(() {
        _moments = _moments.map((m) => m.id == updated.id ? updated : m).toList();
        _commentingIds.remove(moment.id);
      });
    } catch (e) {
      if (!mounted) return;
      if (ctrl.text.trim().isEmpty) {
        ctrl.text = text;
      }
      setState(() => _commentingIds.remove(moment.id));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('评论发送失败：$e')),
      );
    }
  }

  Future<void> _deleteMoment(CompanionMomentModel moment) async {
    final idx = _moments.indexWhere((m) => m.id == moment.id);
    if (idx < 0) return;
    setState(() {
      _moments = _moments.where((m) => m.id != moment.id).toList();
    });
    try {
      await PlayModesApiService.instance.deleteMoment(moment.id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final restored = List<CompanionMomentModel>.from(_moments);
        restored.insert(idx.clamp(0, restored.length), moment);
        _moments = restored;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除动态失败，已恢复：$e')),
      );
    }
  }

  void _openComposeSheet(List<CharacterCardModel> characters) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: tokens.accent.withValues(alpha: 0.36),
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '✨ 召唤好友发一条新动态',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'TA 会自动结合酒馆剧情与日常私聊记忆发朋友圈，其他好友还可能冲进评论区吃醋串门！',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.secondaryText,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            '指定发布角色（留空则随机挑选好友）',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('🎲 随机好友'),
                                selected: _selectedCharacterId == null,
                                onSelected: (_) {
                                  setState(() => _selectedCharacterId = null);
                                  setSheetState(() {});
                                },
                              ),
                              for (final ch in characters.take(10))
                                ChoiceChip(
                                  label: Text(ch.name),
                                  selected: _selectedCharacterId == ch.id,
                                  onSelected: (_) {
                                    setState(() => _selectedCharacterId = ch.id);
                                    setSheetState(() {});
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _topicCtrl,
                            maxLength: 80,
                            decoration: InputDecoration(
                              hintText: '可选话题提示，如：今晚约会、深夜咖啡、暗搓搓吃醋…',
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
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: _allowCrossComments,
                            title: Text(
                              '开启好友串门吃醋修罗场',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            subtitle: Text(
                              '允许通讯录里的其他角色抢沙发吐槽或暗暗吃醋',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.secondaryText,
                              ),
                            ),
                            onChanged: (v) {
                              setState(() => _allowCrossComments = v);
                              setSheetState(() {});
                            },
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                _generateMoment();
                              },
                              style: FilledButton.styleFrom(
                                backgroundColor: tokens.accent,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 13),
                              ),
                              icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                              label: const Text('立即生成动态'),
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
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final characters = ref.watch(characterListProvider);
    final friends = ref.watch(companionDirectoryProvider).companions;
    final width = MediaQuery.sizeOf(context).width;
    final isCompact = width < 520;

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
          '墨屿朋友圈',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
        actions: [
          IconButton(
            tooltip: '刷新动态',
            onPressed: _loading ? null : _loadMoments,
            icon: Icon(Icons.refresh_rounded, color: tokens.primaryText),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const Key('moments_generate_button'),
              onPressed: _generating ? null : () => _openComposeSheet(characters),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.accent,
                foregroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 10 : 14,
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
                  : const Icon(Icons.auto_awesome_rounded, size: 16),
              label: Text(isCompact ? '发动态' : '召唤好友发动态'),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadMoments,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: EdgeInsets.fromLTRB(
                      isCompact ? 12 : 20,
                      14,
                      isCompact ? 12 : 20,
                      28,
                    ),
                    children: [
                      // 顶部氛围横幅卡片
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              tokens.accent
                                  .withValues(alpha: tokens.isDark ? 0.24 : 0.14),
                              tokens.secondaryAccent
                                  .withValues(alpha: tokens.isDark ? 0.18 : 0.10),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: tokens.accent.withValues(alpha: 0.34),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                color: tokens.accent.withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              alignment: Alignment.center,
                              child: const Text('✨', style: TextStyle(fontSize: 22)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '角色动态圈 · 跨角色吃醋修罗场',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '已联动 ${friends.length} 位伴侣好友记忆，评论即刻收回复，点击卡片可一键去私聊或推门入戏',
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      color: tokens.secondaryText,
                                      height: 1.4,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (_moments.isEmpty)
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
                              const Text('🌸', style: TextStyle(fontSize: 42)),
                              const SizedBox(height: 12),
                              Text(
                                '朋友圈暂时还很安静',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '点击下方按钮，让角色好友结合你们最近的酒馆剧情发第一条活人感朋友圈吧！',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12.8,
                                  color: tokens.secondaryText,
                                  height: 1.5,
                                ),
                              ),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: _generating ? null : _generateMoment,
                                style: FilledButton.styleFrom(
                                  backgroundColor: tokens.accent,
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                                label: Text(_generating ? '正在生成中…' : '立即刷新第一条动态'),
                              ),
                            ],
                          ),
                        )
                      else
                        for (final moment in _moments) ...[
                          _buildMomentCard(moment, tokens),
                          const SizedBox(height: 14),
                        ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildMomentCard(
    CompanionMomentModel moment,
    TavernThemeTokens tokens,
  ) {
    final accent = moment.accentColor;
    final cmtCtrl = _controllerFor(moment.id);
    final isCommenting = _commentingIds.contains(moment.id);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withValues(alpha: tokens.isDark ? 0.78 : 0.92),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 顶部头像与作者信息
          Row(
            children: [
              ClipOval(
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: TavernPortraitImage(
                    source: moment.portraitUrl,
                    enableVideo: false,
                    enableAnimation: false,
                    maxDecodeWidth: 160,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            moment.characterName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(moment.moodEmoji, style: const TextStyle(fontSize: 14)),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${moment.characterTitle.isNotEmpty ? '${moment.characterTitle} · ' : ''}${formatPlayRelativeTime(moment.createdAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.8,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                icon: Icon(Icons.more_horiz_rounded, color: tokens.secondaryText),
                onSelected: (value) {
                  if (value == 'companion') {
                    context.push('/companion/${moment.characterId}');
                  } else if (value == 'tavern') {
                    context.push('/chat/${moment.characterId}');
                  } else if (value == 'delete') {
                    _deleteMoment(moment);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'companion', child: Text('💬 找 TA 私聊')),
                  PopupMenuItem(value: 'tavern', child: Text('🍸 推门进酒馆剧情')),
                  PopupMenuItem(value: 'delete', child: Text('🗑️ 删除这条动态')),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          // 动态正文
          Text(
            moment.content,
            style: TextStyle(
              fontSize: 14.6,
              height: 1.65,
              color: tokens.primaryText,
            ),
          ),
          if (moment.locationTag.isNotEmpty || moment.topicTag.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (moment.topicTag.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '# ${moment.topicTag}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                if (moment.locationTag.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Text(
                      '📍 ${moment.locationTag}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          // 操作按钮条（Wrap 防 360px 溢出）
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => _toggleLike(moment),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: moment.likedByUser
                        ? const Color(0xFFFB7185).withValues(alpha: 0.16)
                        : tokens.surfaceElevated.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: moment.likedByUser
                          ? const Color(0xFFFB7185).withValues(alpha: 0.5)
                          : tokens.glassBorder,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        moment.likedByUser
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 15,
                        color: moment.likedByUser
                            ? const Color(0xFFFB7185)
                            : tokens.secondaryText,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        moment.likes.isEmpty ? '点赞' : '赞 ${moment.likes.length}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: moment.likedByUser
                              ? const Color(0xFFFB7185)
                              : tokens.primaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => context.push('/companion/${moment.characterId}'),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: tokens.surfaceElevated.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: tokens.glassBorder),
                  ),
                  child: Text(
                    '💬 去私聊',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => context.push('/chat/${moment.characterId}'),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.13),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: accent.withValues(alpha: 0.36)),
                  ),
                  child: Text(
                    '🍸 进酒馆剧情',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
          // 点赞与评论互动区
          if (moment.likes.isNotEmpty || moment.comments.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: tokens.isDark ? 0.55 : 0.72),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: tokens.glassBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (moment.likes.isNotEmpty) ...[
                    Row(
                      children: [
                        const Icon(
                          Icons.favorite_rounded,
                          size: 13.5,
                          color: Color(0xFFFB7185),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            moment.likes.join('、'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (moment.comments.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Divider(height: 1, color: tokens.glassBorder),
                      ),
                  ],
                  for (final c in moment.comments) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 7),
                      child: RichText(
                        text: TextSpan(
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: tokens.primaryText,
                          ),
                          children: [
                            TextSpan(
                              text: c.authorName,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                color: c.authorType == 'user'
                                    ? tokens.accent
                                    : c.authorAccent,
                              ),
                            ),
                            if (c.isJealous)
                              WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: Container(
                                  margin: const EdgeInsets.only(left: 5),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFA855F7)
                                        .withValues(alpha: 0.18),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    '吃醋串门',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFFA855F7),
                                    ),
                                  ),
                                ),
                              ),
                            if (c.replyToName.isNotEmpty)
                              TextSpan(
                                text: ' 回复 ${c.replyToName}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            TextSpan(text: '：${c.content}'),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          // 评论输入框
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: cmtCtrl,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submitComment(moment),
                  style: TextStyle(fontSize: 13, color: tokens.primaryText),
                  decoration: InputDecoration(
                    hintText: '评论这条动态，TA 会立刻回复你…',
                    hintStyle: TextStyle(
                      fontSize: 12.5,
                      color: tokens.secondaryText,
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    filled: true,
                    fillColor: tokens.surfaceElevated.withValues(alpha: 0.55),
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
              FilledButton(
                onPressed: isCommenting ? null : () => _submitComment(moment),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
                child: isCommenting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('发送'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
