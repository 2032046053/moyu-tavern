import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/domain/portrait_media.dart';
import '../domain/worldbook_package.dart';
import 'worldbook_controller.dart';

/// 世界书库（公共角色世界书广场：供用户免费浏览并下载入自己账号，上架统一在网页版管理后台操作）
class WorldbookLibraryView extends ConsumerStatefulWidget {
  const WorldbookLibraryView({super.key});

  @override
  ConsumerState<WorldbookLibraryView> createState() =>
      _WorldbookLibraryViewState();
}

class _WorldbookLibraryViewState extends ConsumerState<WorldbookLibraryView> {
  bool _onlyOwned = false;
  String _searchQuery = '';
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _showBookDetailSheet(
    BuildContext context,
    WorldbookPackageModel book,
    String userId,
    bool isOwned,
  ) {
    final tokens = context.tavernTokens;
    final prefs = ref.read(uiPreferencesProvider);
    final needsLazyLoad = !book.entriesLoaded &&
        book.entries.isEmpty &&
        book.effectiveEntriesCount > 0;
    Future<WorldbookPackageModel?>? detailFuture;
    if (needsLazyLoad) {
      detailFuture =
          ref.read(worldbookLibraryProvider.notifier).loadBookDetail(book.id);
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return FutureBuilder<WorldbookPackageModel?>(
          future: detailFuture,
          builder: (_, snap) {
            final activeBook = snap.data ?? book;
            final loadingEntries =
                needsLazyLoad && snap.connectionState == ConnectionState.waiting;
            return DraggableScrollableSheet(
              initialChildSize: 0.76,
              minChildSize: 0.5,
              maxChildSize: 0.92,
              expand: false,
              builder: (_, scrollCtrl) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: GlassSurface(
                    blur: prefs.glassBlur + 6,
                    color: tokens.surfaceElevated,
                    borderRadius: BorderRadius.circular(26),
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 38,
                            height: 4,
                            decoration: BoxDecoration(
                              color:
                                  tokens.secondaryText.withOpacityCompat(0.35),
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Expanded(
                          child: ListView(
                            controller: scrollCtrl,
                            children: [
                              // 顶部封面与标题概要
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(14),
                                    child: SizedBox(
                                      width: 82,
                                      height: 108,
                                      child: TavernPortraitImage(
                                        source: activeBook.coverAsset,
                                        maxDecodeWidth: 260,
                                        alignment: const Alignment(0, -0.35),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          activeBook.title,
                                          style: TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w700,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          '发布者：${activeBook.author} · ${activeBook.downloadsCount} 次获取',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          children: activeBook.tags.map((t) {
                                            return Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 2.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: activeBook.accentColor
                                                    .withOpacityCompat(0.16),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                t,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: activeBook.accentColor,
                                                ),
                                              ),
                                            );
                                          }).toList(),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              Text(
                                activeBook.summary,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.5,
                                  color: tokens.primaryText,
                                ),
                              ),
                              if (activeBook.bundledCharacter != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.all(11),
                                  decoration: BoxDecoration(
                                    color: activeBook.accentColor
                                        .withOpacityCompat(0.12),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: activeBook.accentColor
                                          .withOpacityCompat(0.35),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.card_giftcard_rounded,
                                        size: 18,
                                        color: activeBook.accentColor,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          '附赠配套角色酒馆：「${activeBook.bundledCharacter!.name}」（下载新书时自动同步至首页书架）',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              const SizedBox(height: 18),
                              Text(
                                '收录世界书词条 (${activeBook.effectiveEntriesCount})',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              const SizedBox(height: 8),
                              if (loadingEntries)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 28),
                                  child: Center(
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                      ),
                                    ),
                                  ),
                                )
                              else
                                ...activeBook.entries.map((entry) {
                                  return Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: tokens.primaryText
                                          .withOpacityCompat(0.05),
                                      borderRadius: BorderRadius.circular(14),
                                      border:
                                          Border.all(color: tokens.glassBorder),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                entry.title,
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: tokens.primaryText,
                                                ),
                                              ),
                                            ),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 7,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: tokens.accent
                                                    .withOpacityCompat(0.15),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                entry.isConstant
                                                    ? '常驻设定'
                                                    : '关键词触发',
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  color: tokens.accent,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '关键词：${entry.keywords}',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: tokens.secondaryText,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          entry.content,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            height: 1.45,
                                            color: tokens.narrationText,
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                }),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 46,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: isOwned
                                  ? tokens.secondaryText.withOpacityCompat(0.35)
                                  : activeBook.accentColor,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: isOwned
                                ? () => Navigator.pop(sheetCtx)
                                : () async {
                                    final messenger =
                                        ScaffoldMessenger.of(context);
                                    final res = await ref
                                        .read(worldbookLibraryProvider.notifier)
                                        .downloadToAccount(
                                          userId: userId,
                                          bookId: activeBook.id,
                                        );
                                    if (sheetCtx.mounted) {
                                      Navigator.pop(sheetCtx);
                                    }
                                    messenger.showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          res.addedCharacter
                                              ? '已免费下载《${activeBook.title}》，配套角色「${res.characterName}」已加入你的书架！'
                                              : '已免费下载《${activeBook.title}》到你的账号，可在任意聊天右侧抽屉开启！',
                                        ),
                                      ),
                                    );
                                  },
                            icon: Icon(
                              isOwned
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.download_rounded,
                              size: 18,
                            ),
                            label: Text(
                              isOwned ? '已收入当前账号' : '免费下载到我的账号',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final currentUser = ref.watch(authControllerProvider).user;
    final userId = currentUser?.id ?? 'u_guest';
    final userGender = currentUser?.gender ?? '';
    final libState = ref.watch(worldbookLibraryProvider);

    final ownedCount = libState.booksForUser(userId).length;
    final q = _searchQuery.trim().toLowerCase();

    final sectionBooks = libState.catalog.where((b) {
      if (userGender == 'female') {
        return b.targetGender == 'female' || b.targetGender == 'all';
      }
      if (userGender == 'male') {
        return b.targetGender == 'male' || b.targetGender == 'all';
      }
      return true;
    }).toList();

    final books = sectionBooks.where((b) {
      if (_onlyOwned && !libState.isDownloaded(userId, b.id)) return false;
      if (q.isEmpty) return true;
      return b.title.toLowerCase().contains(q) ||
          b.summary.toLowerCase().contains(q) ||
          b.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();

    final sectionChipLabel = userGender == 'female'
        ? '女生书库 (${sectionBooks.length})'
        : userGender == 'male'
            ? '男生书库 (${sectionBooks.length})'
            : '全部书库 (${sectionBooks.length})';

    final isDesktop = isDesktopTavernLayout(context);
    final isTablet = isTabletTavernLayout(context);
    final useGrid = isTabletOrDesktopLayout(context);
    final hPad = isDesktop ? 4.0 : (isTablet ? 22.0 : 18.0);

    return CustomScrollView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      cacheExtent: 640,
      slivers: [
        // 顶部书库筛选栏（与酒馆书架、装扮中心统一为单行紧凑圆角胶囊，防窄屏溢出）
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(isDesktop ? 18 : hPad, 4, isDesktop ? 18 : hPad, 10),
            child: SingleChildScrollView(
              key: const Key('worldbook_filter_bar'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  TavernFilterPill(
                    label: sectionChipLabel,
                    selected: !_onlyOwned,
                    onTap: () => setState(() => _onlyOwned = false),
                  ),
                  const SizedBox(width: 8),
                  TavernFilterPill(
                    label: '账号已领 ($ownedCount)',
                    selected: _onlyOwned,
                    onTap: () => setState(() => _onlyOwned = true),
                  ),
                ],
              ),
            ),
          ),
        ),

        // 搜索栏
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(isDesktop ? 18 : hPad, 0, isDesktop ? 18 : hPad, 12),
            child: GlassSurface(
              blur: 12,
              borderRadius: BorderRadius.circular(14),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                height: 39,
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: tokens.secondaryText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (v) => setState(() => _searchQuery = v),
                        style: TextStyle(
                          fontSize: 13.5,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '搜索角色世界书、设定关键词…',
                          hintStyle: TextStyle(
                            fontSize: 13,
                            color: tokens.secondaryText.withOpacityCompat(0.75),
                          ),
                          border: InputBorder.none,
                        ),
                      ),
                    ),
                    if (_searchQuery.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          _searchCtrl.clear();
                          setState(() => _searchQuery = '');
                        },
                        child: Icon(
                          Icons.cancel_rounded,
                          size: 16,
                          color: tokens.secondaryText,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // 书库列表
        if (books.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 60, 28, 24),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _onlyOwned
                            ? Icons.auto_stories_outlined
                            : Icons.search_off_rounded,
                        size: 26,
                        color: tokens.accent,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _onlyOwned ? '当前账号暂未下载任何世界书，快去免费领取吧' : '暂无匹配的世界书',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
            sliver: useGrid
                ? SliverLayoutBuilder(
                    builder: (ctx, sliverConstraints) {
                      final w = sliverConstraints.crossAxisExtent;
                      final cols = w >= 1060 ? 3 : 2;
                      return SliverGrid(
                        key: const Key('worldbook_multi_grid'),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 16,
                          mainAxisExtent: isTablet ? 192 : 184,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final book = books[index];
                            final isOwned =
                                libState.isDownloaded(userId, book.id);
                            return _WorldbookCardItem(
                              book: book,
                              isOwned: isOwned,
                              blur: prefs.glassBlur,
                              onTapDetail: () => _showBookDetailSheet(
                                context,
                                book,
                                userId,
                                isOwned,
                              ),
                              onDownload: () async {
                                final messenger =
                                    ScaffoldMessenger.of(context);
                                final res = await ref
                                    .read(worldbookLibraryProvider.notifier)
                                    .downloadToAccount(
                                      userId: userId,
                                      bookId: book.id,
                                    );
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      res.addedCharacter
                                          ? '免费获取成功！配套新角色「${res.characterName}」已同步加入首页书架'
                                          : '《${book.title}》已免费收入你的账号',
                                    ),
                                    duration: const Duration(seconds: 2),
                                  ),
                                );
                              },
                            );
                          },
                          childCount: books.length,
                        ),
                      );
                    },
                  )
                : SliverList.separated(
                    addAutomaticKeepAlives: false,
                    itemCount: books.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 14),
                    itemBuilder: (context, index) {
                      final book = books[index];
                      final isOwned = libState.isDownloaded(userId, book.id);
                      return _WorldbookCardItem(
                        book: book,
                        isOwned: isOwned,
                        blur: prefs.glassBlur,
                        onTapDetail: () =>
                            _showBookDetailSheet(context, book, userId, isOwned),
                        onDownload: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final res = await ref
                              .read(worldbookLibraryProvider.notifier)
                              .downloadToAccount(
                                userId: userId,
                                bookId: book.id,
                              );
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text(
                                res.addedCharacter
                                    ? '免费获取成功！配套新角色「${res.characterName}」已同步加入首页书架'
                                    : '《${book.title}》已免费收入你的账号',
                              ),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),
      ],
    );
  }
}

class _WorldbookCardItem extends StatelessWidget {
  const _WorldbookCardItem({
    required this.book,
    required this.isOwned,
    required this.blur,
    required this.onTapDetail,
    required this.onDownload,
  });

  final WorldbookPackageModel book;
  final bool isOwned;
  final double blur;
  final VoidCallback onTapDetail;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDynamicCover =
        PortraitMediaTypeExt.inferFromUrl(book.coverAsset).isDynamic;

    return RepaintBoundary(
      child: TavernPressScale(
        pressedScale: 0.984,
        child: Container(
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isOwned
                  ? book.accentColor.withOpacityCompat(0.38)
                  : tokens.glassBorder,
              width: 0.9,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacityCompat(tokens.isDark ? 0.22 : 0.055),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: onTapDetail,
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 左侧立绘书封
                    ClipRRect(
                      borderRadius: BorderRadius.circular(13),
                      child: SizedBox(
                        width: 82,
                        height: 112,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            TavernPortraitImage(
                              source: book.coverAsset,
                              maxDecodeWidth: 260,
                              alignment: const Alignment(0, -0.35),
                            ),
                            if (isDynamicCover)
                              Positioned(
                                top: 5,
                                right: 5,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5.5,
                                    vertical: 1.8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: book.accentColor
                                        .withOpacityCompat(0.90),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    '动态',
                                    style: TextStyle(
                                      fontSize: 9,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            Positioned(
                              left: 5,
                              bottom: 5,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacityCompat(0.62),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${book.effectiveEntriesCount} 词条',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),

                    // 右侧详情与免费下载按钮
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            book.summary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.38,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 5,
                            runSpacing: 4,
                            children: book.tags.take(3).map((t) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6.5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      book.accentColor.withOpacityCompat(0.14),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  t,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: book.accentColor,
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 9),
                          Row(
                            children: [
                              Icon(
                                Icons.downloading_rounded,
                                size: 13,
                                color: tokens.secondaryText,
                              ),
                              const SizedBox(width: 3),
                              Expanded(
                                child: Text(
                                  '${book.downloadsCount} 旅人已领',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 30),
                                child: FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: isOwned
                                        ? tokens.primaryText
                                            .withOpacityCompat(0.12)
                                        : book.accentColor,
                                    foregroundColor: isOwned
                                        ? tokens.secondaryText
                                        : Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 4,
                                    ),
                                    minimumSize: const Size(0, 30),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                  ),
                                  onPressed: isOwned ? onTapDetail : onDownload,
                                  child: Text(
                                    isOwned ? '✓ 已入库' : '免费下载',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: const TextStyle(
                                      fontSize: 11.8,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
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
      ),
    );
  }
}
