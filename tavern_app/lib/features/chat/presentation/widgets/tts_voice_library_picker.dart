import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/audio/character_tts_service.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/theme/tavern_theme.dart';

/// 嵌在音色输入框下方的「快捷音源库精选条」：
/// 自动根据当前 TTS 渠道/模型列出收藏音色 + 高频预置音色，点击即选，右侧一键打开完整音源库
class TtsQuickVoiceStrip extends ConsumerWidget {
  const TtsQuickVoiceStrip({
    super.key,
    required this.provider,
    required this.selectedVoiceId,
    required this.onSelected,
    required this.onOpenFullLibrary,
    this.model = '',
    this.baseUrl = '',
    this.openLibraryButtonKey,
  });

  final String provider;
  final String model;
  final String baseUrl;
  final String selectedVoiceId;
  final ValueChanged<String> onSelected;
  final VoidCallback onOpenFullLibrary;
  final Key? openLibraryButtonKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final voiceState = ref.watch(characterVoiceProvider);
    final cleanSelected = selectedVoiceId.trim();
    final items = TtsVoiceLibraryItem.localCatalogFor(
      provider,
      model: model,
      baseUrl: baseUrl,
      favorites: voiceState.favoriteVoices,
    );
    final quickItems = items.take(8).toList();
    final providerHint = switch (provider.trim().toLowerCase()) {
      'gemini' => 'Gemini 音源',
      'fish' => 'Fish Audio 音源',
      'edge' => '微软神经音源',
      _ => TtsVoiceLibraryItem.isCosyVoiceOrSiliconFlow(
              baseUrl: baseUrl,
              model: model,
            )
          ? 'CosyVoice / OpenAI 音源'
          : 'OpenAI 兼容音源',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(
              Icons.graphic_eq_rounded,
              size: 14,
              color: tokens.accent,
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                '快捷选取（$providerHint）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.8,
                  fontWeight: FontWeight.w700,
                  color: tokens.secondaryText,
                ),
              ),
            ),
            TextButton.icon(
              key: openLibraryButtonKey,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                foregroundColor: tokens.accent,
              ),
              onPressed: onOpenFullLibrary,
              icon: const Icon(Icons.library_music_rounded, size: 15),
              label: const Text(
                '打开音源库',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ChoiceChip(
                key: const Key('tts_quick_chip_auto'),
                label: const Text(
                  '自动贴脸映射',
                  style: TextStyle(fontSize: 11.6),
                ),
                selected: cleanSelected.isEmpty,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selectedColor: tokens.accent.withOpacityCompat(0.22),
                onSelected: (_) => onSelected(''),
              ),
              for (final item in quickItems) ...[
                const SizedBox(width: 6),
                ChoiceChip(
                  key: Key('tts_quick_chip_${item.voiceId}'),
                  label: Text(
                    item.isFavorite ? '★ ${item.shortLabel}' : item.shortLabel,
                    style: const TextStyle(fontSize: 11.6),
                  ),
                  selected: cleanSelected == item.voiceId,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selectedColor: tokens.accent.withOpacityCompat(0.22),
                  onSelected: (_) => onSelected(item.voiceId),
                ),
              ],
              const SizedBox(width: 6),
              ActionChip(
                avatar: Icon(
                  Icons.manage_search_rounded,
                  size: 14,
                  color: tokens.accent,
                ),
                label: Text(
                  provider.trim().toLowerCase() == 'fish'
                      ? '搜索云端音源…'
                      : '更多音源…',
                  style: TextStyle(
                    fontSize: 11.6,
                    fontWeight: FontWeight.w600,
                    color: tokens.accent,
                  ),
                ),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onPressed: onOpenFullLibrary,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 打开「TTS 音源库快捷选取」自适应弹窗：
/// - 返回 `''` 表示清除固定音色（恢复角色自动映射）
/// - 返回非空字符串表示用户选中的 `voiceId`
/// - 返回 `null` 表示取消关闭
Future<String?> showTtsVoiceLibrarySheet(
  BuildContext context,
  WidgetRef ref, {
  required String provider,
  String model = '',
  String baseUrl = '',
  String apiKey = '',
  String? savedModelId,
  String initialVoiceId = '',
  String title = 'TTS 音源库快捷选取',
}) {
  return showTavernAdaptiveModal<String>(
    context: context,
    desktopMaxWidth: 680,
    desktopMaxHeightFactor: 0.88,
    builder: (_) => _TtsVoiceLibrarySheet(
      provider: provider,
      model: model,
      baseUrl: baseUrl,
      apiKey: apiKey,
      savedModelId: savedModelId,
      initialVoiceId: initialVoiceId,
      title: title,
    ),
  );
}

class _TtsVoiceLibrarySheet extends ConsumerStatefulWidget {
  const _TtsVoiceLibrarySheet({
    required this.provider,
    required this.model,
    required this.baseUrl,
    required this.apiKey,
    this.savedModelId,
    required this.initialVoiceId,
    required this.title,
  });

  final String provider;
  final String model;
  final String baseUrl;
  final String apiKey;
  final String? savedModelId;
  final String initialVoiceId;
  final String title;

  @override
  ConsumerState<_TtsVoiceLibrarySheet> createState() =>
      _TtsVoiceLibrarySheetState();
}

class _TtsVoiceLibrarySheetState extends ConsumerState<_TtsVoiceLibrarySheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _customIdCtrl = TextEditingController();
  final TextEditingController _customNameCtrl = TextEditingController();

  List<TtsVoiceLibraryItem> _voices = const [];
  bool _loading = false;
  String _notice = '';
  String _sourceFilter = 'all'; // 'all' | 'favorite' | 'upstream' | 'builtin'
  String _genderFilter = 'all'; // 'all' | 'female' | 'male'
  bool _showCustomBookmark = false;
  bool _savingBookmark = false;

  @override
  void initState() {
    super.initState();
    final favs = ref.read(characterVoiceProvider).favoriteVoices;
    _voices = TtsVoiceLibraryItem.localCatalogFor(
      widget.provider,
      model: widget.model,
      baseUrl: widget.baseUrl,
      favorites: favs,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _refreshCatalog(includeUpstream: true);
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _customIdCtrl.dispose();
    _customNameCtrl.dispose();
    super.dispose();
  }

  String get _providerLabel => switch (widget.provider.trim().toLowerCase()) {
        'gemini' => 'Gemini 情感演艺',
        'fish' => 'Fish Audio 声优库',
        'edge' => '微软神经语音（免费）',
        _ => TtsVoiceLibraryItem.isCosyVoiceOrSiliconFlow(
                baseUrl: widget.baseUrl,
                model: widget.model,
              )
            ? 'SiliconFlow / CosyVoice2'
            : 'OpenAI 兼容 TTS',
      };

  Future<void> _refreshCatalog({
    bool includeUpstream = true,
    bool onlyMine = false,
  }) async {
    setState(() => _loading = true);
    final res = await ref
        .read(characterVoiceProvider.notifier)
        .queryVoiceCatalog(
          provider: widget.provider,
          baseUrl: widget.baseUrl,
          apiKey: widget.apiKey,
          model: widget.model,
          savedModelId: widget.savedModelId,
          search: _searchCtrl.text.trim(),
          includeUpstream: includeUpstream,
          onlyMine: onlyMine,
        );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _voices = res.voices;
      _notice = res.error ?? res.notice;
    });
  }

  Future<void> _toggleFavorite(TtsVoiceLibraryItem item) async {
    final ctrl = ref.read(characterVoiceProvider.notifier);
    String? err;
    if (item.isFavorite) {
      err = await ctrl.deleteFavoriteVoice(
        item.favoriteId.isNotEmpty ? item.favoriteId : item.voiceId,
      );
    } else {
      err = await ctrl.saveFavoriteVoice(item);
    }
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(err)),
      );
      return;
    }
    final latestFavs = ref.read(characterVoiceProvider).favoriteVoices;
    final favMap = {
      for (final f in latestFavs)
        if (f.provider == widget.provider.trim().toLowerCase()) f.voiceId: f,
    };
    setState(() {
      _voices = _voices.map((v) {
        final fav = favMap[v.voiceId];
        return v.copyWith(
          isFavorite: fav != null,
          favoriteId: fav?.favoriteId ?? '',
        );
      }).toList();
    });
  }

  Future<void> _saveCustomBookmarkAndPick() async {
    final vid = _customIdCtrl.text.trim();
    if (vid.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('请先填写要收藏的音色 ID 或 Reference ID')),
      );
      return;
    }
    setState(() => _savingBookmark = true);
    final label = _customNameCtrl.text.trim().isNotEmpty
        ? _customNameCtrl.text.trim()
        : vid;
    final item = TtsVoiceLibraryItem(
      voiceId: vid,
      name: label,
      provider: widget.provider.trim().toLowerCase(),
      gender: _genderFilter,
      badge: '我的收藏',
      description: '手动收藏的自定义音源 ID',
      modelHint: widget.model,
      source: 'favorite',
      isFavorite: true,
    );
    final err = await ref
        .read(characterVoiceProvider.notifier)
        .saveFavoriteVoice(item);
    if (!mounted) return;
    setState(() => _savingBookmark = false);
    if (err != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(err)),
      );
      return;
    }
    Navigator.of(context).pop(vid);
  }

  Future<void> _auditionVoiceItem(TtsVoiceLibraryItem item) async {
    final err = await ref.read(characterVoiceProvider.notifier).auditionVoice(
          voiceConfig: CharacterVoiceConfig(
            voicePresetId: item.gender == 'male' ? 'ancient_noble_male' : 'sakura_genki',
            customVoiceId: item.voiceId,
          ),
          sampleText: '「你好呀，旅人，这是「${item.shortLabel}」的试听声线，希望你会喜欢哦。」',
          savedModelId: widget.savedModelId,
          provider: widget.provider,
          baseUrl: widget.baseUrl,
          apiKey: widget.apiKey,
          model: widget.model,
        );
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(err)),
      );
      return;
    }
    final notice = ref.read(characterVoiceProvider).lastNotice;
    if (notice.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          behavior: SnackBarBehavior.floating,
          content: Text(notice),
        ),
      );
    }
  }

  List<TtsVoiceLibraryItem> _computeFiltered(
    List<TtsVoiceLibraryItem> allFavs,
  ) {
    final providerNorm = widget.provider.trim().toLowerCase();
    final merged = <TtsVoiceLibraryItem>[];
    final seen = <String>{};

    void push(TtsVoiceLibraryItem v) {
      if (v.voiceId.isEmpty || seen.contains(v.voiceId)) return;
      seen.add(v.voiceId);
      merged.add(v);
    }

    for (final f in allFavs) {
      if (f.provider == providerNorm) push(f);
    }
    for (final v in _voices) {
      push(v);
    }

    final q = _searchCtrl.text.trim().toLowerCase();
    return merged.where((v) {
      if (_sourceFilter == 'favorite' && !v.isFavorite) return false;
      if (_sourceFilter == 'upstream' && !v.isUpstream) return false;
      if (_sourceFilter == 'builtin' && v.source != 'builtin') return false;
      if (_genderFilter == 'female' && v.gender != 'female') return false;
      if (_genderFilter == 'male' && v.gender != 'male') return false;
      if (q.isEmpty) return true;
      return v.voiceId.toLowerCase().contains(q) ||
          v.name.toLowerCase().contains(q) ||
          v.description.toLowerCase().contains(q) ||
          v.badge.toLowerCase().contains(q) ||
          v.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDesktop = isTabletOrDesktopLayout(context);
    final voiceState = ref.watch(characterVoiceProvider);
    final providerNorm = widget.provider.trim().toLowerCase();
    final matchingFavCount = voiceState.favoriteVoices
        .where((f) => f.provider == providerNorm)
        .length;
    final upstreamCount = _voices.where((v) => v.isUpstream).length;
    final filtered = _computeFiltered(voiceState.favoriteVoices);
    final cleanCurrent = widget.initialVoiceId.trim();

    return Container(
      key: const Key('tts_voice_library_sheet'),
      width: double.infinity,
      constraints: BoxConstraints(
        maxHeight:
            MediaQuery.sizeOf(context).height * (isDesktop ? 0.86 : 0.88),
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: isDesktop
            ? BorderRadius.circular(24)
            : const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: tokens.accent.withOpacityCompat(isDesktop ? 0.34 : 0.16),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          top: false,
          bottom: !isDesktop,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isDesktop)
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(top: 10, bottom: 4),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),

              // 顶部标题栏
              Padding(
                padding: EdgeInsets.fromLTRB(
                  18,
                  isDesktop ? 16 : 8,
                  10,
                  10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            tokens.accent.withOpacityCompat(0.24),
                            tokens.secondaryAccent.withOpacityCompat(0.16),
                          ],
                        ),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        Icons.library_music_rounded,
                        size: 19,
                        color: tokens.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.model.trim().isNotEmpty
                                ? '$_providerLabel | ${widget.model.trim()}'
                                : _providerLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (providerNorm == 'fish' || providerNorm == 'openai')
                      Tooltip(
                        message: '同步上游音源库 / 我的复刻音色',
                        child: IconButton(
                          key: const Key('tts_voice_lib_refresh_btn'),
                          visualDensity: VisualDensity.compact,
                          onPressed: _loading
                              ? null
                              : () => _refreshCatalog(includeUpstream: true),
                          icon: _loading
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: tokens.accent,
                                  ),
                                )
                              : Icon(
                                  Icons.cloud_sync_rounded,
                                  size: 20,
                                  color: tokens.accent,
                                ),
                        ),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),

              // 搜索与筛选区
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 38,
                            child: TextField(
                              key: const Key('tts_voice_lib_search'),
                              controller: _searchCtrl,
                              onChanged: (_) => setState(() {}),
                              onSubmitted: (_) {
                                if (providerNorm == 'fish') {
                                  _refreshCatalog(includeUpstream: true);
                                }
                              },
                              style: TextStyle(
                                fontSize: 13,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                prefixIcon: Icon(
                                  Icons.search_rounded,
                                  size: 17,
                                  color: tokens.secondaryText,
                                ),
                                suffixIcon: _searchCtrl.text.isNotEmpty
                                    ? IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        icon: const Icon(
                                          Icons.cancel_rounded,
                                          size: 15,
                                        ),
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() {});
                                          if (providerNorm == 'fish') {
                                            _refreshCatalog(
                                              includeUpstream: true,
                                            );
                                          }
                                        },
                                      )
                                    : null,
                                hintText: providerNorm == 'fish'
                                    ? '搜索 Fish Audio 社区声优（如 少女 / 温柔 / 公子）…'
                                    : '搜索音色名、ID、性格标签（如 少女 / 御姐 / 低沉）…',
                                hintStyle: TextStyle(
                                  fontSize: 12.2,
                                  color: tokens.secondaryText,
                                ),
                                filled: true,
                                fillColor:
                                    tokens.primaryText.withOpacityCompat(0.045),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(11),
                                  borderSide:
                                      BorderSide(color: tokens.glassBorder),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(11),
                                  borderSide:
                                      BorderSide(color: tokens.glassBorder),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (providerNorm == 'fish') ...[
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            key: const Key('tts_voice_lib_cloud_search_btn'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 38),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                              ),
                            ),
                            onPressed: _loading
                                ? null
                                : () => _refreshCatalog(includeUpstream: true),
                            icon: const Icon(Icons.travel_explore_rounded,
                                size: 16),
                            label: const Text(
                              '搜云端',
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _filterPill(
                            tokens,
                            '全部音源',
                            _sourceFilter == 'all',
                            () => setState(() => _sourceFilter = 'all'),
                          ),
                          const SizedBox(width: 6),
                          _filterPill(
                            tokens,
                            '★ 我的收藏 ($matchingFavCount)',
                            _sourceFilter == 'favorite',
                            () => setState(() => _sourceFilter = 'favorite'),
                          ),
                          if (upstreamCount > 0 || providerNorm == 'fish') ...[
                            const SizedBox(width: 6),
                            _filterPill(
                              tokens,
                              '云端/复刻 ($upstreamCount)',
                              _sourceFilter == 'upstream',
                              () => setState(() => _sourceFilter = 'upstream'),
                            ),
                          ],
                          if (providerNorm != 'fish') ...[
                            const SizedBox(width: 6),
                            _filterPill(
                              tokens,
                              '官方内置',
                              _sourceFilter == 'builtin',
                              () => setState(() => _sourceFilter = 'builtin'),
                            ),
                          ],
                          const SizedBox(width: 10),
                          for (final g in const [
                            ('all', '全性别'),
                            ('female', '女声'),
                            ('male', '男声'),
                          ]) ...[
                            _filterPill(
                              tokens,
                              g.$2,
                              _genderFilter == g.$1,
                              () => setState(() => _genderFilter = g.$1),
                              secondary: true,
                            ),
                            const SizedBox(width: 5),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              if (_notice.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.accent.withOpacityCompat(0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: tokens.accent.withOpacityCompat(0.28),
                      ),
                    ),
                    child: Text(
                      _notice,
                      style: TextStyle(
                        fontSize: 11.8,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                ),

              // 主音色列表
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
                  children: [
                    // 1. 恢复角色贴脸自动映射选项
                    InkWell(
                      key: const Key('tts_voice_lib_auto_btn'),
                      borderRadius: BorderRadius.circular(13),
                      onTap: () => Navigator.of(context).pop(''),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: cleanCurrent.isEmpty
                              ? tokens.accent.withOpacityCompat(
                                  tokens.isDark ? 0.18 : 0.11,
                                )
                              : tokens.primaryText.withOpacityCompat(0.035),
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(
                            color: cleanCurrent.isEmpty
                                ? tokens.accent
                                : tokens.glassBorder,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 17,
                              color: tokens.accent,
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '跟随角色 10 套贴脸声线自动映射（清空固定音色）',
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  Text(
                                    '不同男女角色自动分配对应音色，不锁死单一声音',
                                    style: TextStyle(
                                      fontSize: 11.4,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (cleanCurrent.isEmpty)
                              Icon(
                                Icons.check_circle_rounded,
                                size: 18,
                                color: tokens.accent,
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    if (_loading && filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 36),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: tokens.accent,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '正在同步音源库音色…',
                              style: TextStyle(
                                fontSize: 12.4,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (filtered.isEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 28,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.primaryText.withOpacityCompat(0.03),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Column(
                          children: [
                            Icon(
                              Icons.music_off_rounded,
                              size: 28,
                              color: tokens.secondaryText,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _sourceFilter == 'favorite'
                                  ? '该渠道下还没有收藏的音色，可点击音色右上角星标或在底部手动收藏 ID'
                                  : '暂未匹配到符合条件的音色，可调整筛选或点下方手动收藏音色 ID',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.4,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      LayoutBuilder(
                        builder: (ctx, box) {
                          final cols = box.maxWidth >= 480 ? 2 : 1;
                          final cardW =
                              cols == 2 ? (box.maxWidth - 10) / 2 : box.maxWidth;
                          return Wrap(
                            spacing: 10,
                            runSpacing: 9,
                            children: filtered.map((item) {
                              final selected = cleanCurrent == item.voiceId;
                              final auditionId = '__audition_${item.voiceId}';
                              final isTesting = voiceState.isBusyFor(auditionId);
                              return SizedBox(
                                width: cardW,
                                child: _buildVoiceCard(
                                  tokens,
                                  item: item,
                                  selected: selected,
                                  isTesting: isTesting,
                                  isSynthesizing:
                                      voiceState.isSynthesizingMessage(
                                    auditionId,
                                  ),
                                ),
                              );
                            }).toList(),
                          );
                        },
                      ),
                  ],
                ),
              ),

              // 底部快速收藏自定义音色 ID 区（特别方便 Fish Audio / CosyVoice 复刻音色复用）
              Divider(height: 1, color: tokens.glassBorder),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextButton.icon(
                            key: const Key('tts_voice_lib_add_fav_toggle'),
                            style: TextButton.styleFrom(
                              alignment: Alignment.centerLeft,
                              visualDensity: VisualDensity.compact,
                              foregroundColor: tokens.accent,
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: () => setState(
                              () => _showCustomBookmark = !_showCustomBookmark,
                            ),
                            icon: Icon(
                              _showCustomBookmark
                                  ? Icons.expand_less_rounded
                                  : Icons.bookmark_add_outlined,
                              size: 17,
                            ),
                            label: Text(
                              _showCustomBookmark
                                  ? '收起手动收藏表单'
                                  : '手动收藏外部音色 / Reference ID 到我的音源库',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_showCustomBookmark) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextField(
                              key: const Key('tts_voice_lib_custom_id_input'),
                              controller: _customIdCtrl,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                labelText: '音色 ID / Reference ID',
                                hintText: providerNorm == 'fish'
                                    ? '粘贴 Fish reference_id'
                                    : '如 speech:xxx 或模型音色 ID',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 1,
                            child: TextField(
                              key: const Key('tts_voice_lib_custom_name_input'),
                              controller: _customNameCtrl,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                labelText: '备注昵称',
                                hintText: '如 温柔姐姐',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          key: const Key('tts_voice_lib_add_fav_submit'),
                          style: FilledButton.styleFrom(
                            backgroundColor: tokens.accent,
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                          ),
                          onPressed: _savingBookmark
                              ? null
                              : _saveCustomBookmarkAndPick,
                          icon: const Icon(Icons.star_rounded, size: 16),
                          label: Text(
                            _savingBookmark ? '保存中…' : '收藏并立即选用',
                            style: const TextStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterPill(
    TavernThemeTokens tokens,
    String label,
    bool selected,
    VoidCallback onTap, {
    bool secondary = false,
  }) {
    final activeColor = secondary ? tokens.secondaryAccent : tokens.accent;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 11.6,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? activeColor : tokens.secondaryText,
        ),
      ),
      selected: selected,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      selectedColor: activeColor.withOpacityCompat(0.18),
      onSelected: (_) => onTap(),
    );
  }

  Widget _buildVoiceCard(
    TavernThemeTokens tokens, {
    required TtsVoiceLibraryItem item,
    required bool selected,
    required bool isTesting,
    required bool isSynthesizing,
  }) {
    final genderBadge = item.gender == 'female'
        ? '女'
        : (item.gender == 'male' ? '男' : '');
    return InkWell(
      key: Key('tts_voice_card_${item.voiceId}'),
      borderRadius: BorderRadius.circular(14),
      onTap: () => Navigator.of(context).pop(item.voiceId),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.fromLTRB(11, 9, 8, 9),
        decoration: BoxDecoration(
          color: selected
              ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.20 : 0.12)
              : tokens.surfaceGlass.withOpacityCompat(
                  tokens.isDark ? 0.48 : 0.72,
                ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? tokens.accent : tokens.glassBorder,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.0,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                if (genderBadge.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: (item.gender == 'female'
                              ? const Color(0xFFFB7299)
                              : const Color(0xFF3B82F6))
                          .withOpacityCompat(0.16),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      genderBadge,
                      style: TextStyle(
                        fontSize: 10.4,
                        fontWeight: FontWeight.w700,
                        color: item.gender == 'female'
                            ? const Color(0xFFFB7299)
                            : const Color(0xFF3B82F6),
                      ),
                    ),
                  ),
                ],
                IconButton(
                  key: Key('tts_voice_fav_${item.voiceId}'),
                  tooltip: item.isFavorite ? '取消收藏' : '收藏到我的音源库',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => _toggleFavorite(item),
                  icon: Icon(
                    item.isFavorite
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 18,
                    color: item.isFavorite
                        ? Colors.amber.shade500
                        : tokens.secondaryText,
                  ),
                ),
                IconButton(
                  key: Key('tts_voice_audition_${item.voiceId}'),
                  tooltip: isTesting ? '停止试听' : '试听该音色',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => _auditionVoiceItem(item),
                  icon: isTesting
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: isSynthesizing
                              ? CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: tokens.accent,
                                )
                              : Icon(
                                  Icons.stop_circle_rounded,
                                  size: 19,
                                  color: tokens.accent,
                                ),
                        )
                      : Icon(
                          Icons.play_circle_outline_rounded,
                          size: 19,
                          color: tokens.accent,
                        ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (item.badge.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5.5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.accent.withOpacityCompat(0.14),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      item.badge,
                      style: TextStyle(
                        fontSize: 10.4,
                        fontWeight: FontWeight.w700,
                        color: tokens.accent,
                      ),
                    ),
                  ),
                Text(
                  item.voiceId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.8,
                    fontFamily: 'monospace',
                    color: tokens.secondaryText,
                  ),
                ),
              ],
            ),
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                item.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.4,
                  height: 1.35,
                  color: tokens.secondaryText,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
