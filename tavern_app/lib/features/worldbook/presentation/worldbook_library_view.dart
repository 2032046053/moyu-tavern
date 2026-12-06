import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../domain/worldbook_package.dart';
import 'worldbook_controller.dart';

/// 世界书库（公共角色世界书广场：支持用户免费下载入自己账号 + 馆长上架新书）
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

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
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
                          color: tokens.secondaryText.withOpacityCompat(0.35),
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
                                    source: book.coverAsset,
                                    alignment: const Alignment(0, -0.35),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      book.title,
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      '发布者：${book.author} · ${book.downloadsCount} 次获取',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: book.tags.map((t) {
                                        return Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: book.accentColor
                                                .withOpacityCompat(0.16),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            t,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: book.accentColor,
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
                            book.summary,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.5,
                              color: tokens.primaryText,
                            ),
                          ),
                          if (book.bundledCharacter != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: book.accentColor.withOpacityCompat(0.12),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color:
                                      book.accentColor.withOpacityCompat(0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.card_giftcard_rounded,
                                    size: 18,
                                    color: book.accentColor,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '附赠配套角色酒馆：「${book.bundledCharacter!.name}」（下载新书时自动同步至首页书架）',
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
                            '收录世界书词条 (${book.entries.length})',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ...book.entries.map((entry) {
                            return Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: tokens.primaryText
                                    .withOpacityCompat(0.05),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: tokens.glassBorder),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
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
                                        padding: const EdgeInsets.symmetric(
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
                                          entry.isConstant ? '常驻设定' : '关键词触发',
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
                              : book.accentColor,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: isOwned
                            ? () => Navigator.pop(sheetCtx)
                            : () async {
                                final messenger = ScaffoldMessenger.of(context);
                                final res = await ref
                                    .read(worldbookLibraryProvider.notifier)
                                    .downloadToAccount(
                                      userId: userId,
                                      bookId: book.id,
                                    );
                                if (sheetCtx.mounted) {
                                  Navigator.pop(sheetCtx);
                                }
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      res.addedCharacter
                                          ? '已免费下载《${book.title}》，配套角色「${res.characterName}」已加入你的书架！'
                                          : '已免费下载《${book.title}》到你的账号，可在任意聊天右侧抽屉开启！',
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
                          style: const TextStyle(fontWeight: FontWeight.w700),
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
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final userId = ref.watch(authControllerProvider).user?.id ?? 'u_guest';
    final libState = ref.watch(worldbookLibraryProvider);

    final ownedCount = libState.booksForUser(userId).length;
    final q = _searchQuery.trim().toLowerCase();

    final books = libState.catalog.where((b) {
      if (_onlyOwned && !libState.isDownloaded(userId, b.id)) return false;
      if (q.isEmpty) return true;
      return b.title.toLowerCase().contains(q) ||
          b.summary.toLowerCase().contains(q) ||
          b.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();

    return CustomScrollView(
      physics: const BouncingScrollPhysics(),
      slivers: [
        // 顶部说明横条 + 馆长「+ 上架新书」按钮
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
            child: Row(
              children: [
                ChoiceChip(
                  label: Text('全部书库 (${libState.catalog.length})'),
                  selected: !_onlyOwned,
                  selectedColor: tokens.accent.withOpacityCompat(0.24),
                  onSelected: (_) => setState(() => _onlyOwned = false),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text('账号已领 ($ownedCount)'),
                  selected: _onlyOwned,
                  selectedColor: tokens.accent.withOpacityCompat(0.24),
                  onSelected: (_) => setState(() => _onlyOwned = true),
                ),
                const Spacer(),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent.withOpacityCompat(0.18),
                    foregroundColor: tokens.accent,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: () => context.push('/publish-worldbook'),
                  icon: const Icon(Icons.library_add_rounded, size: 16),
                  label: const Text(
                    '上架新书',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ),

        // 搜索栏
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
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
              padding: const EdgeInsets.only(top: 56),
              child: Center(
                child: Text(
                  _onlyOwned ? '当前账号暂未下载任何世界书，快去免费领取吧' : '暂无匹配的世界书',
                  style: TextStyle(fontSize: 13.5, color: tokens.secondaryText),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
            sliver: SliverList.separated(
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

    return GlassSurface(
      blur: blur,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(13),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTapDetail,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 左侧立绘书封
            ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: SizedBox(
                width: 84,
                height: 114,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    TavernPortraitImage(
                      source: book.coverAsset,
                      alignment: const Alignment(0, -0.35),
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
                          '${book.entries.length} 词条',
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
            const SizedBox(width: 13),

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
                      fontSize: 15.5,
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
                      fontSize: 12.2,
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
                          color: book.accentColor.withOpacityCompat(0.14),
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
                      Text(
                        '${book.downloadsCount} 旅人已领',
                        style: TextStyle(
                          fontSize: 11,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const Spacer(),
                      SizedBox(
                        height: 30,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: isOwned
                                ? tokens.primaryText.withOpacityCompat(0.12)
                                : book.accentColor,
                            foregroundColor:
                                isOwned ? tokens.secondaryText : Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          onPressed: isOwned ? onTapDetail : onDownload,
                          child: Text(
                            isOwned ? '✓ 已入库' : '免费下载',
                            style: const TextStyle(
                              fontSize: 12,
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
    );
  }
}
